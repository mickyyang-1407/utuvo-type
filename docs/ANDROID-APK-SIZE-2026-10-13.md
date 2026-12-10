# Android release APK 瘦身評估（2026-10-13）

分支 `claude/android-apk-slim`（從 `claude/android-0c-rerank` 18f7994 切出）。
所有大小都來自本機實際跑 `./gradlew :app:assembleRelease` 產出的 unsigned APK（簽章只多幾 KB）＝ GitHub 下載大小。

## 結論

**已做（commit 28d6ca5）**：release APK 不帶 x86／x86_64 原生庫，**202.9 → 141.9 MB**。
跟基準逐檔比對，只少 3 個 x86 的 .so，其餘（dex、assets、arm 的庫）逐位元組相同。

**另修（commit 097e88f，跟瘦身無關、分開標）**：拿掉 onnxruntime 自帶的 Microsoft 遙測啟動器，見 §5。

**已代決並實作 B（2026-10-13，orchestrator 依 Micky「你幫我決定，該做就做」代決）**：自編精簡 ORT minimal＋.ort 模型，
release APK **113.2 MB**（113,215,382 B）；.so 不壓縮、32 位元照舊支援。細節見 §7。

**當時的選項**（數字都是實測）：

| # | 組合（都已排除 x86） | APK 下載 | arm64 機安裝後磁碟 | 代價 |
|---|---|---|---|---|
| 現況 | 已做 | **141.9 MB** | 141.9 MB | — |
| A | ＋ORT 精簡版（仍讀 .onnx） | 119.8 MB | 119.8 MB | 要自己維護 ORT 建置；app 一行不改 |
| B | ＋ORT minimal 版（讀 .ort） | 113.2 MB | 113.2 MB | 同上＋模型檔換成 .ort 格式 |
| C | ＋壓縮 .so | 92.8 MB | 165.7 MB | 安裝時解壓，磁碟 +23.8 MB |
| D | ＋B＋壓縮 .so | **82.1 MB** | 126.1 MB | B 與 C 的代價 |
| E | ＋只出 arm64 | 130.3 MB | 130.3 MB | 32 位元手機裝不了 |
| F | ＋E＋壓縮 .so | 86.8 MB | 159.7 MB | E 與 C 的代價 |

E 可以疊在任何一列上，再省 11.6 MB 下載（壓縮後約 6.0 MB）。

**我的建議**：先做 **B**（113.2 MB）。速度跟官方版一樣（§3），載入模型時的記憶體還少 24 MB（對鍵盤程序是好事），而且不含遙測。
要不要再加 C（壓縮 .so，降到 82 MB）是「下載大小 vs 手機空間」的取捨，由你決定。
E（放棄 32 位元）不建議：只省 11.6 MB，卻讓一批手機直接裝不了。

## 1. 每個 .so 的大小與誰需要它（基準 APK）

| 檔案 | arm64-v8a | armeabi-v7a | x86 | x86_64 | 誰用 |
|---|---|---|---|---|---|
| libtranslate_jni.so（ML Kit 翻譯） | 16.4 MB | 11.6 MB | 17.3 MB | 17.4 MB | 翻譯 |
| liblitertlm_jni.so（Gemma 智慧整理） | 22.2 MB | —（套件本身沒出） | — | 26.4 MB | 手機上整理 |
| libonnxruntime.so（0c 重排） | 34.2 MB | 已排除 | 已排除 | release 已排除 | 0c AI 選字 |
| libonnxruntime4j_jni.so | 0.1 MB | — | — | — | 同上 |
| 小計 | 72.9 MB | 11.6 MB | 17.3 MB | 43.7 MB | |

其他：0c 模型 35.8 MB、詞庫 .dat 9.6 MB、classes.dex 2.9 MB（都以不壓縮方式存放）。

- 32 位元（armeabi-v7a）手機本來就**沒有** Gemma 與 0c，原生功能只剩翻譯。
- 本機模擬器（Apple Silicon）是 **arm64-v8a**；x86_64 的庫只有 Intel Mac 上的模擬器用得到。debug 版保留 x86，不影響。
- x86 Chromebook 靠系統內建的 ARM 轉譯，照樣能裝 arm64 版。

## 2. 支援機型（E：只出 arm64）

- 拿掉 armeabi-v7a 之後，32 位元系統的手機（低階 Android Go 機、部分便宜平板／電視盒）會出現「無法安裝」。
- 查不到可信的公開市佔數字，我們自己也沒有機型統計，所以沒辦法量化影響多少人。
- 折衷做法：出兩個 APK（arm64 版＋32 位元版）。GitHub Release 放兩個檔，使用者要自己選對。

## 3. ONNX Runtime 精簡版（只含 0c 用到的運算）

做法：從 ORT v1.31.0 原始碼，用官方的 `--include_ops_by_config` 只編 0c 模型用到的 op（28 種；優化後 23 種），arm64、`--no_telemetry`、`--use_nnapi`。
Java 類別與 `libonnxruntime4j_jni.so` 直接沿用官方 AAR，只換掉 `libonnxruntime.so`。JNI 只靠 `OrtGetApiBase` 加兩個 EP 符號連過去，已核對對得上。

| 變體 | libonnxruntime.so | release APK | 單次重排中位數（4 輪×5 次） | 載入模型 PSS | 0c 測試 |
|---|---|---|---|---|---|
| 官方 1.31.0 | 34.2 MB | 141.9 MB | 33–45 ms（暖機後） | +74 MB | 5/5 |
| 精簡、讀 .onnx（MinSizeRel） | 12.1 MB | **119.8 MB** | 41–48 ms | +62 MB | 5/5 |
| 精簡、讀 .onnx（Release＋LTO） | 14.2 MB | 121.9 MB | 37–43 ms | +64 MB | — |
| minimal、讀 .ort（MinSizeRel） | 5.3 MB | **113.2 MB** | 34–38 ms（有一輪 58） | +50 MB | 5/5（含跟 oracle 逐筆對分數） |
| minimal、讀 .ort（Release＋LTO） | 6.2 MB | 114.1 MB | 39–51 ms | +50 MB | — |

- 速度都在模擬器的雜訊範圍內，沒有變慢。MinSizeRel 不比 Release 慢，所以用體積較小的 MinSizeRel。
- 速度是在 emulator-5554、獨立 package `com.utuvo.type.ortslim` 上跑 `ZcRerankOnDeviceTest#measureMemoryAndSpeed` 量的。
- **B 要改的東西**：①依賴從 Maven 改成 repo 內的 AAR（約 2.4 MB），或把 .so 放進 jniLibs ②模型 asset 換成 `.ort`（35.95 MB，比 .onnx 多 0.15 MB），用 `python -m onnxruntime.tools.convert_onnx_models_to_ort --optimization_style Fixed` 產生 ③androidTest 用檔案路徑載入的地方，副檔名要改成 `.ort`。`ZcReranker` 用 ByteBuffer 載入，不用改。
- **A 要改的東西**：只換依賴（AAR／.so），程式與模型都不動。
- **維護成本**：ORT 升版或 0c 模型改了 op，都要重編一次。依賴原始碼都在本機時約 3–5 分鐘；第一次要下載原始碼與依賴，這台機器網路慢時約 10 分鐘。
- 產物與腳本（已編好的 `min-msr.aar`／`reduced-msr.aar`、op config、`zc.ort`、建置／量測腳本）：`~/Projects/ai-pipeline/tasks/type-0c-reranker-2026-10-13/ort-reduced/`（未進 git）。
- 建置指令（v1.31.0 原始碼）：
  `python tools/ci_build/build.py --config MinSizeRel --android --android_abi arm64-v8a --android_api 29 --build_shared_lib --skip_tests --use_nnapi --no_telemetry --disable_ml_ops --minimal_build extended --include_ops_by_config required_operators.config --enable_reduced_operator_type_support --android_sdk_path … --android_ndk_path …/27.2.12479018`
  （A 拿掉 `--minimal_build extended`、`--enable_reduced_operator_type_support`，config 改用原始 .onnx 加優化後兩份 op 的聯集）

## 4. 壓縮 .so（jniLibs.useLegacyPackaging = true）

| .so（arm64） | 原始 | 壓縮後 |
|---|---|---|
| liblitertlm_jni.so | 22.2 MB | 9.7 MB |
| libonnxruntime.so（官方） | 34.2 MB | 12.9 MB |
| libtranslate_jni.so | 16.4 MB | 6.8 MB |
| libtranslate_jni.so（v7a） | 11.6 MB | 6.0 MB |

- 下載：141.9 → 92.8 MB（少 49 MB）。
- 安裝後磁碟：系統會把該機 ABI 的 .so 解壓到 app 的 lib 資料夾。arm64 機＝APK 92.8 MB＋解出 72.9 MB＝165.7 MB，比現在（141.9 MB，直接從 APK 讀）**多 23.8 MB**。疊在 B 上則多 12.9 MB（82.1＋44.0＝126.1 MB）。
- 首次安裝與每次更新都多一次解壓（數秒）。功能不變，程式沒有用到 `nativeLibraryDir` 路徑。
- 0c 模型 .onnx 也能壓到 21.6 MB（少 14 MB），但現在是直接 mmap 讀取，要改成首次使用時解到 files/，屬程式改動，不在這次範圍。

## 5. 順手發現：onnxruntime 自帶 Microsoft 遙測（已修，097e88f）

- 官方 `onnxruntime-android:1.31.0` 的 AAR 用 ContentProvider（`ai.onnxruntime.TelemetryInitializer`）在**每次程序啟動時**載入 34 MB 的 `libonnxruntime.so`，並建立 1DS 遙測客戶端（`mobile.events.data.microsoft.com`）。原始碼裡的 SessionCreation 事件欄位包含模型 hash、模型檔名、裝置類型等。
- 1.31.0 這版自己初始化失敗（logcat：`ORTTelemetry ... UnsatisfiedLinkError isDeviceIdCollectionEnabled`）。模擬器跑完整套 0c 測試期間，該 uid 的 TCP 連線取樣 0 筆。**但只要 ORT 升版修掉這個不一致，就會真的開始送。**
- 跟 `PRIVACY.md`「本機 deterministic 路徑不聯網」衝突，所以在 manifest 用 `tools:node="remove"` 拿掉。合併後的 manifest 裡 TelemetryInitializer 從 1 個變 0 個，0c 測試 5/5。
- 方案 A／B 自己編的 ORT 加了 `--no_telemetry`，從根本上不含遙測。

## 6. 驗證紀錄

- `./gradlew :core:test :app:testDebugUnitTest :app:assembleRelease`：core 92/0、app 96/0、release 141,933,555 B。
- `ZcRerankOnDeviceTest`（ANDROID_SERIAL=emulator-5554）：正式 package 5/5；隔離 package（telemetryprobe／ortslim）在官方、A、B 各 5/5。
- 干擾：另一個行程同時在 emulator-5554 跑 uiautomator，還會 force-stop com.utuvo.type。有一輪測試就是被它在測試中途 force-stop 打斷的（logcat：`Killing … due to from pid 11124`），所以之後改用獨立 package。
- 待查（不在本票）：ML Kit 翻譯帶了 `com.google.android.datatransport:transport-backend-cct`，可能也會送使用紀錄給 Google。

## 7. 已實作：B（自編精簡 ORT minimal＋.ort）

| 檔案 | 是什麼 | 怎麼來 |
|---|---|---|
| `android/ort/zc-d512-slim-w4.onnx` | 0c 模型原始檔（從 assets 搬來，同一個 git blob，repo 沒變大） | ai-pipeline `type-0c-reranker-2026-10-13` 的 slim-w4 |
| `android/ort/required_operators.config` | 0c 用到的 op 清單（優化後 23 種） | `build-ort.sh model` 產生 |
| `android/app/src/main/assets/zc/zc-d512-slim-w4.ort` | App 實際載入的模型（ORT 格式，35.95 MB，不壓縮、mmap） | `build-ort.sh model` |
| `android/ort/onnxruntime-android-1.31.0-zc-minimal.aar` | 官方 AAR（Maven Central，sha256 `72683787…40a7`）只留 arm64，`libonnxruntime.so` 換成自編版（5.33 MB） | `build-ort.sh runtime` |
| `android/ort/build-ort.sh` | 重建腳本；釘 ORT v1.31.0 commit `402979ac`、NDK 27.2.12479018、官方 AAR sha256 | — |

- 重建：`android/ort/build-ort.sh all`（從零約 8 分鐘，快取在 `~/Library/Caches/utuvo-type-ort`）。目前 commit 的產物就是這支腳本從空快取跑出來的。
- `.ort` 轉換**不是逐位元組可重現**：同一份 .onnx 兩次轉出 sha 不同、op 清單相同。所以重建後的驗收標準是分數對上 oracle，不是比 sha：
  - JVM `:core:test` 的 `ZcRerankTest.neuralScoresMatchOracle`（電腦版完整 ORT 直接讀 .ort）
  - 模擬器 `ZcRerankOnDeviceTest.onDeviceScoresMatchOracle`
- 自編 `.so` 匯出 `OrtGetApiBase`、`OrtSessionOptionsAppendExecutionProvider_CPU`／`_Nnapi`，正好是官方 JNI 需要的符號；不含遙測字串（`--no_telemetry`）。
- 其他 ABI（armeabi-v7a、x86、x86_64）的 AAR 不帶 ORT，0c 在載入時捕捉 `UnsatisfiedLinkError` 後自動關閉，跟以前 32 位元的行為一樣；Intel 主機的 x86_64 模擬器從此也沒有 0c（本機模擬器是 arm64，不受影響）。
- 驗證（2026-10-13 22:03）：
  - `:core:test` 92/0、`:app:testDebugUnitTest` 96/0、`:app:assembleRelease` 綠（`--rerun-tasks`）。
  - release APK 113,215,382 B（`unzip -l` 合計 113,570,755 B；`libonnxruntime.so` 5,328,904、`.ort` 35,954,320，都是 Stored）。
  - 模擬器 `ZcRerankOnDeviceTest` 5/5（emulator-5554，正式 package，無外來干擾）。
  - credscan 乾淨：`.ort` 超過掃描上限，親查字串後以 sha256 放行。
