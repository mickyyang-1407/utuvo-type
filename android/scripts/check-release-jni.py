#!/usr/bin/env python3
"""檢查R8處理後的AAB或APK。APK須另以--mapping指定同一版的mapping.txt。可單獨執行，將Android SDK的dexdump放入PATH即可。"""

import argparse
import hashlib
import re
import struct
import subprocess
import sys
import tempfile
from collections import Counter, defaultdict
from pathlib import Path
from zipfile import BadZipFile, ZipFile


ORT = "ai/onnxruntime/"
LM = "com/google/ai/edge/litertlm/"
TRANSLATE = "com/google/mlkit/nl/translate/internal/TranslateJni"

# 原生端用FindClass、GetMethodID或GetStaticMethodID查找。須核對完整簽名，
# 包含非公開建構子，以及從傳入物件取得類別後才查找的回呼。
CALLBACKS = {
    ORT + "TensorInfo": ["<init>([J[Ljava/lang/String;I)V"],
    ORT + "MapInfo": ["<init>(III)V"],
    ORT + "NodeInfo": ["<init>(Ljava/lang/String;Lai/onnxruntime/ValueInfo;)V"],
    ORT + "SequenceInfo": ["<init>(II)V", "<init>(ILai/onnxruntime/MapInfo;)V"],
    ORT + "OnnxMap": ["<init>(JJLai/onnxruntime/MapInfo;)V"],
    ORT + "OnnxSequence": ["<init>(JJLai/onnxruntime/SequenceInfo;)V"],
    ORT + "OnnxTensor": ["<init>(JJLai/onnxruntime/TensorInfo;)V"],
    ORT + "OnnxSparseTensor": ["<init>(JJILai/onnxruntime/TensorInfo;)V"],
    ORT + "OnnxModelMetadata": ["<init>(" + "Ljava/lang/String;" * 5 + "J[Ljava/lang/String;)V"],
    ORT + "OrtException": ["<init>(ILjava/lang/String;)V"],
    ORT + "OrtSession$SessionOptions$EpContextDataReadCallbackRegistration": ["<init>(J)V"],
    ORT + "OrtSession$SessionOptions$EpContextDataReadCallback": ["read(Ljava/lang/String;)[B"],
    ORT + "OrtModelCompilationOptions$EpContextDataWriteCallback": ["write(Ljava/lang/String;[B)V"],
    ORT + "OnnxValue": [],
    ORT + "ValueInfo": [],
    LM + "BenchmarkInfo": ["<init>(DDIIDD)V"],
    LM + "EmbeddingResponse": ["<init>([F)V"],
    LM + "LiteRtLmJniException": ["<init>(Ljava/lang/String;)V"],
    LM + "InputData$Audio": ["getBytes()[B"],
    LM + "InputData$Image": ["getBytes()[B"],
    LM + "InputData$Text": ["getText()Ljava/lang/String;"],
    LM + "SamplerConfig": ["getTopK()I", "getTopP()D", "getTemperature()D", "getSeed()I"],
    LM + "SamplerParameters": ["getTopK()I", "getTopP()F", "getTemperature()F"],
    LM + "NoRepeatNgramConfig": [
        "getNoRepeatNgramSize()Ljava/lang/Integer;", "getWindowSize()Ljava/lang/Integer;",
    ],
    LM + "RepetitionPenaltyConfig": [
        "getRepetitionPenalty()Ljava/lang/Float;", "getPresencePenalty()Ljava/lang/Float;",
        "getFrequencyPenalty()Ljava/lang/Float;", "getWindowSize()Ljava/lang/Integer;",
    ],
    LM + "ThinkingConfig": ["getEnableThinking()Z", "getThinkingTokenBudget()I"],
    TRANSLATE: [
        "static newLoadingException(I)Ljava/lang/Exception;", "static newTranslateException(I)Ljava/lang/Exception;",
    ],
}
for owner, method in (
    ("LiteRtLmJni$JniMessageCallback", "onMessage"),
    ("Conversation$JniMessageCallbackImpl", "onMessage"),
    ("LiteRtLmJni$JniInferenceCallback", "onNext"),
    ("Session$JniInferenceCallbackImpl", "onNext"),
):
    CALLBACKS[LM + owner] = [method + "(Ljava/lang/String;)V", "onDone()V", "onError(ILjava/lang/String;)V"]

# 對照套件的classes.jar，這三個原生符號在Android版沒有對應的Java宣告。
UNBOUND = {
    "Java_ai_onnxruntime_OrtSession_00024SessionOptions_addMIGraphX",
    "Java_com_google_wrappers_file_columnio_jni_mainJNI_ToMemTabletData",
    "Java_com_google_wrappers_i18n_segmenter_universal_1segmenter_mainJNI_UniversalSegmenterWrap_1SegmentTokenForJava",
}
LIBRARIES = {"libonnxruntime.so", "libonnxruntime4j_jni.so", "liblitertlm_jni.so", "libtranslate_jni.so"}
# 對照這一版原生庫的完整Java_*名稱集合。升級相依套件時先核對增刪，再更新摘要。
# 按名稱排序、以換行連接，不含結尾換行。防止某個必要入口消失後，只剩下的入口比對成功。
JNI_NAMES = {
    "liblitertlm_jni.so": "20d37b133511b2551a9a1c0f5dea754bcdcaa91e5a38bcd109725592e0db56d4",
    "libonnxruntime4j_jni.so": "1ed1873c5f98005cdff05f5f9eb26c17288520b54f0a47917d027070f3c102d5",
    "libtranslate_jni.so": "9fe367bcaf742a9ca0f8b0f8356e51a90a91fdd9fa55d58923953df7a24db903",
}
# ONNX Runtime 1.31.0以--no_telemetry編譯，Manifest也移除了TelemetryInitializer。
# 只略過這九個已停用的完整宣告，新增方法或改簽名仍會被攔下。
DISABLED_TELEMETRY = {
    "createClientInstance()V", "deleteClientInstance()V",
    "dispatchCallback(Ljava/lang/String;I[Ljava/lang/Object;[B)V",
    "isDeviceIdCollectionEnabled()Z", "onCostChange(Z)V", "onPowerChange(ZZ)V",
    "setCacheFilePath(Ljava/lang/String;)V",
    "setDeviceInfo(" + "Ljava/lang/String;" * 3 + ")V",
    "setSystemInfo(" + "Ljava/lang/String;" * 7 + ")V",
}
JNI_LIBRARIES = {ORT: "libonnxruntime4j_jni.so", LM: "liblitertlm_jni.so", TRANSLATE: "libtranslate_jni.so"}
# 升級相依套件時，也要找到新增的FindClass字串或方法簽名內的類別。
CLASS_REFERENCE = re.compile(
    rb"(?:\0|L)((?:ai/onnxruntime/|com/google/ai/edge/litertlm/|com/google/mlkit/)[\w$/]+)(?=\0|;)"
)


def jni_name(text):
    return (text.replace("_", "_1").replace("/", "_").replace("$", "_00024")
            .replace(";", "_2").replace("[", "_3"))


def dex_definitions(bundle, dexdump, apk):
    # 只認DEX的類別和成員定義。字串表、型別參照、mapping都不能證明方法還能呼叫。
    classes, native = {}, set()
    with tempfile.TemporaryDirectory() as tmp:
        dex = Path(tmp) / "classes.dex"
        for name in bundle.namelist():
            if not re.fullmatch(("" if apk else "base/dex/") + r"classes\d*\.dex", name):
                continue
            dex.write_bytes(bundle.read(name))
            dump = subprocess.check_output([dexdump, str(dex)]).decode(errors="replace")
            for owner in re.findall(r"Class descriptor\s*: 'L([^']+);'", dump):
                classes[owner] = set()
            for owner, method, sig, flags in re.findall(
                r"\(in L([^']+);\)\s+name\s*: '([^']+)'\s+type\s*: '(\([^']+)'\s+access\s*: ([^\n]+)", dump
            ):
                classes[owner].add(("static " if "STATIC" in flags else "") + method + sig)
                if "NATIVE" in flags:
                    symbol = "Java_" + jni_name(owner) + "_" + jni_name(method)
                    long_name = symbol + "__" + jni_name(sig[1:sig.index(")")])
                    native.add((owner, method + sig, symbol, long_name))
    return classes, native


def jni_exports(data):
    """只計入ELF動態符號表中可供JNI連結的函式。字串殘留或外部匯入都不算。"""
    if data[:4] != b"\x7fELF" or data[4:6] not in (b"\x01\x01", b"\x02\x01"):
        raise ValueError("原生庫不是支援的ELF格式")
    wide = data[4] == 2
    offset, = struct.unpack_from("<Q" if wide else "<I", data, 40 if wide else 32)
    stride, count = struct.unpack_from("<HH", data, 58 if wide else 46)
    section = struct.Struct("<IIQQQQIIQQ" if wide else "<IIIIIIIIII")
    symbol = struct.Struct("<IBBHQQ" if wide else "<IIIBBH")
    if stride != section.size or not count or offset + count * stride > len(data):
        raise ValueError("原生庫區段表不完整")
    sections = [section.unpack_from(data, offset + i * stride) for i in range(count)]
    exports = set()
    for header in sections:
        if header[1] != 11:  # SHT_DYNSYM
            continue
        start, size, link = header[4:7]
        if link >= count or header[9] != symbol.size or size % symbol.size or start + size > len(data):
            raise ValueError("動態符號表不完整")
        strings, length = sections[link][4:6]
        if strings + length > len(data):
            raise ValueError("動態字串表不完整")
        for pos in range(start, start + size, symbol.size):
            entry = symbol.unpack_from(data, pos)
            info, other, index = entry[1:4] if wide else entry[3:6]
            # 已定義的全域或弱符號，可見度為DEFAULT或PROTECTED。
            if not index or info >> 4 not in (1, 2) or info & 15 != 2 or other & 3 not in (0, 3):
                continue
            begin = strings + entry[0]
            if begin < strings + length and data.startswith(b"Java_", begin):
                end = data.index(b"\0", begin, strings + length)
                exports.add(data[begin:end].decode("ascii"))
    return exports - UNBOUND


def required_symbols(native):
    required = defaultdict(list)
    counts = Counter(short for _, _, short, _ in native)
    for owner, signature, short, long_name in sorted(native):
        if owner == ORT + "telemetry/HttpClient" and signature in DISABLED_TELEMETRY:
            continue
        library = next((lib for prefix, lib in JNI_LIBRARIES.items() if owner.startswith(prefix)), None)
        if library is None:
            raise ValueError(f"尚未指定原生庫「{owner}.{signature}」")
        # 多載的每一組參數都要有對應實作，不能拿另一個多載或短名抵數。
        required[library].append((long_name,) if counts[short] > 1 else (short, long_name))
    return required


def verify(bundle, dexdump, apk=False, mapping_file=None):
    if apk:
        if not mapping_file:
            raise ValueError("APK須指定同一版的R8映射")
        mapping = mapping_file.read_bytes()
    else:
        path = "BUNDLE-METADATA/com.android.tools.build.obfuscation/proguard.map"
        if path not in bundle.namelist():
            raise ValueError("AAB沒有附上R8映射")
        mapping = bundle.read(path)
    renamed = re.finditer(rb"^(com\.utuvo\.type\.\S+) -> (\S+):$", mapping, re.M)
    if not mapping.startswith(b"# compiler: R8") or not any(m[1] != m[2] for m in renamed):
        raise ValueError("找不到Type經R8改名的紀錄")
    classes, native = dex_definitions(bundle, dexdump, apk)
    errors = []
    for owner, methods in CALLBACKS.items():
        if owner not in classes:
            errors.append(f"缺少類別「{owner}」")
        else:
            for method in methods:
                if method not in classes[owner]:
                    errors.append(f"缺少方法「{owner}.{method}」")

    # 逐一核對每個ABI的Java_*入口，含多載簽名。新增原生庫須先查明回呼。
    expected = required_symbols(native)
    declarations = {name for _, _, short, long_name in native for name in (short, long_name)}
    packaged = {n for n in bundle.namelist() if n.endswith(".so")}
    prefix = "lib/" if apk else "base/lib/"
    required = {prefix + "arm64-v8a/" + lib for lib in LIBRARIES}
    required.add(prefix + "armeabi-v7a/libtranslate_jni.so")
    for name in sorted(required - packaged):
        errors.append(f"缺少原生庫「{name}」")
    for name in sorted(packaged):
        lib = Path(name).name
        if lib not in LIBRARIES:
            errors.append(f"尚未檢查的原生庫「{name}」")
        data = bundle.read(name)
        references = {s.decode() for s in CLASS_REFERENCE.findall(data)}
        for owner in sorted(references - CALLBACKS.keys() - classes.keys()):
            errors.append(f"{name}找不到類別「{owner}」")
        names = {s.decode() for s in re.findall(rb"\0(Java_\w+)(?=\0)", data)}
        digest = hashlib.sha256("\n".join(sorted(names)).encode()).hexdigest()
        if lib in JNI_NAMES and digest != JNI_NAMES[lib]:
            errors.append(f"{name}的JNI入口已變更，請核對{len(names)}個入口及回呼")
        exports = jni_exports(data)
        if lib.endswith("_jni.so") and not exports:
            errors.append(f"找不到JNI入口「{name}」")
        for symbol in sorted(exports - declarations):
            errors.append(f"{name}缺少對應的native方法「{symbol}」")
        missing = [names[0] for names in expected[lib] if exports.isdisjoint(names)]
        for symbol in missing:
            errors.append(f"{name}缺少JNI實作「{symbol}」")
        count = len(expected[lib])
        print(f"{name}已對上{len(exports & declarations)}/{len(exports)}個JNI入口，"
              f"反向核對{count - len(missing)}/{count}個宣告", flush=True)
    return errors


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path)
    parser.add_argument("--dexdump", default="dexdump")
    parser.add_argument("--mapping", type=Path)
    args = parser.parse_args()
    try:
        files = sorted(args.package.glob("*.apk")) if args.package.is_dir() else [args.package]
        if not files:
            raise ValueError("找不到要檢查的APK")
        errors = []
        for package in files:
            print(f"檢查{package.name}", flush=True)
            with ZipFile(package) as bundle:
                errors.extend(verify(bundle, args.dexdump, package.suffix == ".apk", args.mapping))
    except (BadZipFile, OSError, ValueError, struct.error, subprocess.CalledProcessError) as error:
        sys.exit(f"無法檢查上架包JNI，{error}")
    if errors:
        print("\n".join(errors[:20]), file=sys.stderr)
        if len(errors) > 20:
            print(f"另有{len(errors) - 20}項未列出", file=sys.stderr)
        sys.exit(f"上架包JNI檢查失敗，共{len(errors)}項")
    print(f"上架包JNI檢查通過，{len(CALLBACKS)}種類別、{sum(map(len, CALLBACKS.values()))}個回呼方法")
