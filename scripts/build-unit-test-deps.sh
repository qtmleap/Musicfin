#!/usr/bin/env bash
# `swiftc` で直接組み立てる単体テストのために、JellyfinSDK を動的ライブラリにする。
# 使い方: build-unit-test-deps.sh <作業ディレクトリ> [swift build の引数...]
# 成功すると、swiftmodule とライブラリを置いたディレクトリを標準出力へ 1 行で返す。
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$1"
shift
mkdir -p "$work/Sources/UnitTestDeps"
: >"$work/Sources/UnitTestDeps/UnitTestDeps.swift"
# アプリと同じ版で検証する。
cp "$root/Musicfin.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" "$work/Package.resolved"
cat >"$work/Package.swift" <<'MANIFEST'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "UnitTestDeps",
    platforms: [.macOS(.v14), .macCatalyst(.v17)],
    products: [.library(name: "UnitTestDeps", type: .dynamic, targets: ["UnitTestDeps"])],
    dependencies: [.package(url: "https://github.com/qtmleap/JellyfinSDK.git", from: "0.2.0")],
    targets: [
        .target(name: "UnitTestDeps", dependencies: [.product(name: "JellyfinSDK", package: "JellyfinSDK")])
    ]
)
MANIFEST
# QuantumLeap の依存にある LicenseList のプラグインは、祖先に `SourcePackages` が無いと失敗する。
args=(--package-path "$work" --scratch-path "$work/SourcePackages" "$@")
swift build "${args[@]}" >&2
# Mac Catalyst 向けでは `--show-bin-path` が実際の出力先とずれるので、できた物から場所を引く。
dirname "$(find "$work/SourcePackages/out/Products" -name libUnitTestDeps.dylib | head -n 1)"
