#!/usr/bin/env python3
"""在工位根目錄執行，預設檢查bundleRelease的產物。僅修改記憶體中的副本。"""

import contextlib
import io
import os
from pathlib import Path
import runpy
import unittest
from unittest.mock import patch
from zipfile import ZipFile

HERE = Path(__file__).resolve().parent
CHECK = runpy.run_path(str(HERE / "check-release-jni.py"))
BUNDLE = Path(os.getenv("JNI_TEST_AAB", HERE.parent / "app/build/outputs/bundle/release/app-release.aab"))
ORT = "base/lib/arm64-v8a/libonnxruntime4j_jni.so"
TRANSLATE = "base/lib/armeabi-v7a/libtranslate_jni.so"


class ReleaseJniTest(unittest.TestCase):
    def check(self, library=None, symbol=None):
        with ZipFile(BUNDLE) as bundle, contextlib.redirect_stdout(io.StringIO()):
            original = bundle.read

            def read(name):
                raw = original(name)
                if name != library:
                    return raw
                needle = symbol.encode() + b"\0"
                self.assertIn(needle, raw)
                return raw.replace(needle, b"X" + needle[1:])

            with patch.object(bundle, "read", read):
                return CHECK["verify"](bundle, os.getenv("DEXDUMP", "dexdump"))

    def test_unmodified_bundle(self):
        self.assertEqual([], self.check())

    def missing(self, library, symbol):
        errors = self.check(library, symbol)
        self.assertTrue(any(library in error and symbol in error for error in errors), errors)

    def test_missing_session_run(self):
        self.missing(ORT, "Java_ai_onnxruntime_OrtSession_run")

    def test_missing_one_overload(self):
        self.missing(ORT, "Java_ai_onnxruntime_OrtSession_createSession__JJ_3BJ")

    def test_missing_entire_armv7_library(self):
        with ZipFile(BUNDLE) as bundle, contextlib.redirect_stdout(io.StringIO()):
            members = bundle.namelist()
            self.assertIn(TRANSLATE, members)
            with patch.object(bundle, "namelist", return_value=[n for n in members if n != TRANSLATE]):
                errors = CHECK["verify"](bundle, os.getenv("DEXDUMP", "dexdump"))
        self.assertTrue(any(TRANSLATE in error for error in errors), errors)

    def test_missing_only_on_armv7(self):
        self.missing(TRANSLATE, "Java_com_google_mlkit_nl_translate_internal_TranslateJni_nativeInit")

    def test_missing_litert(self):
        self.missing("base/lib/arm64-v8a/liblitertlm_jni.so",
                     "Java_com_google_ai_edge_litertlm_LiteRtLmJni_nativeCancelProcess")


if __name__ == "__main__":
    unittest.main()
