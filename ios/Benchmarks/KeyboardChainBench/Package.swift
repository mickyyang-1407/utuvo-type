// swift-tools-version: 6.0
// 鍵盤整條流程量測（Mac）：直接編譯 ios/Shared 的產品原始檔（Sources/KeyboardChainBench/Product 是符號連結），
// 用真的 SpeechTranscriber＋Apple Intelligence 把測試音檔跑過「辨識 → 停頓標點 → 字典／數字 → 背景智慧整理」。
// 用法見 README.md。
import PackageDescription

let package = Package(
    name: "KeyboardChainBench",
    platforms: [.macOS("26.0")],
    targets: [
        // Sources/UTUVOTypeCore 是指向 repo 根目錄 Sources/UTUVOTypeCore 的符號連結（worktree 換名也能編）。
        .target(name: "UTUVOTypeCore"),
        .executableTarget(
            name: "KeyboardChainBench",
            dependencies: ["UTUVOTypeCore"]
        ),
    ]
)
