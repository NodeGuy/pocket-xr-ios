#!/bin/bash
# The core's unit tests and checks on Linux, in the official Swift image (Docker), for machines with no Swift of their
# own (cloud sessions). Not the real thing: CI on a Mac is. Here a stand-in replaces the few parts of Apple's simd the
# core uses, Glibc stands in for Darwin, and the socket code is patched only to compile (no socket is opened). The
# repository is not touched: everything is copied to a fresh folder. Linux only (GNU sed); no network in the container.
#   bash scripts/linux-core-check.sh          (needs a running Docker daemon; pulls swift:6.1-noble once)
set -euo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W"/Sources/simd "$W"/Sources/PocketXRCore "$W"/Sources/CoreChecks "$W"/Tests/PocketXRCoreTests
cp "$R"/Sources/PocketXRCore/*.swift "$W"/Sources/PocketXRCore/
cp "$R"/Tests/PocketXRCoreTests/*.swift "$W"/Tests/PocketXRCoreTests/
cp "$R"/Sources/PocketXRCore/*.swift "$R"/Checks/*.swift "$W"/Sources/CoreChecks/
sed -i 's/^import Darwin$/import Glibc/' "$W"/Sources/PocketXRCore/*.swift "$W"/Sources/CoreChecks/*.swift
cat > "$W"/Sources/simd/simd.swift <<'SHIM'
// A Linux stand-in for the few parts of Apple's simd module that Pocket XR's core uses. Test harness only.
public struct simd_float4x4: Equatable {
    public var columns: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    public init(columns: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)) { self.columns = columns }
    public init(diagonal d: SIMD4<Float>) {
        columns = (SIMD4(d.x, 0, 0, 0), SIMD4(0, d.y, 0, 0), SIMD4(0, 0, d.z, 0), SIMD4(0, 0, 0, d.w))
    }
    public subscript(_ c: Int) -> SIMD4<Float> {
        get { switch c { case 0: return columns.0; case 1: return columns.1; case 2: return columns.2; default: return columns.3 } }
        set { switch c { case 0: columns.0 = newValue; case 1: columns.1 = newValue; case 2: columns.2 = newValue; default: columns.3 = newValue } }
    }
    public static func == (a: Self, b: Self) -> Bool {
        a.columns.0 == b.columns.0 && a.columns.1 == b.columns.1 && a.columns.2 == b.columns.2 && a.columns.3 == b.columns.3
    }
    public static func * (a: Self, v: SIMD4<Float>) -> SIMD4<Float> {
        a.columns.0 * v.x + a.columns.1 * v.y + a.columns.2 * v.z + a.columns.3 * v.w
    }
    public static func * (a: Self, b: Self) -> Self {
        Self(columns: (a * b.columns.0, a * b.columns.1, a * b.columns.2, a * b.columns.3))
    }
}
public let matrix_identity_float4x4 = simd_float4x4(diagonal: SIMD4(1, 1, 1, 1))
public func simd_length<T: SIMD>(_ v: T) -> T.Scalar where T.Scalar: FloatingPoint { (v * v).sum().squareRoot() }
public func simd_clamp<T: SIMD>(_ v: T, _ lo: T, _ hi: T) -> T where T.Scalar: Comparable & FloatingPoint {
    v.replacing(with: lo, where: v .< lo).replacing(with: hi, where: v .> hi)
}
SHIM
cat > "$W"/Package.swift <<'PKG'
// swift-tools-version:5.10
import PackageDescription
let package = Package(name: "PXRLinux", targets: [
    .target(name: "simd", path: "Sources/simd"),
    .target(name: "PocketXRCore", dependencies: ["simd"], path: "Sources/PocketXRCore"),
    .testTarget(name: "PocketXRCoreTests", dependencies: ["PocketXRCore"], path: "Tests/PocketXRCoreTests"),
    .executableTarget(name: "CoreChecks", dependencies: ["simd"], path: "Sources/CoreChecks"),
])
PKG
# Linux's sockets differ in types and a few constants. The harness never opens a socket; this only lets it compile.
for f in "$W"/Sources/PocketXRCore/{GlassesNet,GlassesNetLog,HostRenderLink,Links}.swift "$W"/Sources/CoreChecks/{GlassesNet,GlassesNetLog,HostRenderLink,Links}.swift; do
  sed -i -e 's/Darwin\./Glibc./g' \
    -e 's/SOCK_STREAM/Int32(SOCK_STREAM.rawValue)/g' \
    -e 's/socket(AF_INET, Int32(SOCK_STREAM.rawValue), IPPROTO_TCP)/socket(AF_INET, Int32(SOCK_STREAM.rawValue), Int32(IPPROTO_TCP))/' \
    -e 's/setsockopt(fd, IPPROTO_TCP,/setsockopt(fd, Int32(IPPROTO_TCP),/' \
    -e 's/SO_NOSIGPIPE/SO_KEEPALIVE/g' \
    -e 's/setsockopt(fd, IPPROTO_IP, IP_BOUND_IF,/setsockopt(fd, Int32(IPPROTO_IP), IP_TOS,/' \
    -e 's/^\( *\)addr\.sin_len = .*$/\1_ = 0/' \
    -e 's/SHUT_RDWR/Int32(SHUT_RDWR)/g' \
    -e 's/MSG_DONTWAIT)/Int32(MSG_DONTWAIT))/g' \
    -e 's/tv_usec: Int32(/tv_usec: Int(/' \
    -e 's/flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0/flags \& Int32(IFF_UP) != 0, flags \& Int32(IFF_LOOPBACK) == 0/' "$f"
done
# Linux has no Library folder for the log.
sed -i 's/FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)\[0\]/(FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: "\/tmp"))/' "$W"/Sources/PocketXRCore/Log.swift "$W"/Sources/CoreChecks/Log.swift

docker run --rm --network none -v "$W":/w -w /w swift:6.1-noble bash -c '
  set -o pipefail
  echo "== core checks"; swift run -q CoreChecks 2>&1 | grep -E "FAIL|core checks|error:" ; c=${PIPESTATUS[0]}
  echo "== unit tests"; swift test > test.log 2>&1; t=$?; grep -E "error:" test.log | head -20; grep -E "Executed [0-9]+ tests" test.log | tail -1
  echo "checks exit $c, tests exit $t"
  rm -rf /w/.build /w/test.log   # made by root in the container: removed here, so the host can clear the folder
  [ "$c" = 0 ] && [ "$t" = 0 ]'
