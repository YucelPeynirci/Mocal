#!/usr/bin/env python3
"""Validate the developer-built arm64 package before signing it."""
from pathlib import Path
import re
import subprocess
import sys


SYSTEM_PREFIXES = ("/System/Library/", "/usr/lib/")


def tool(*args):
    return subprocess.check_output(args, text=True)


def version(text):
    return tuple(int(part) for part in text.split("."))


def audit(bundle, limit):
    bundle = bundle.resolve()
    binaries = mach_files(bundle)
    highest = (14, 0)
    for path in bundle.rglob("*"):
        if path.is_symlink():
            if not path.resolve(strict=True).is_relative_to(bundle):
                raise ValueError(f"{path.relative_to(bundle)} points outside the bundle")
            continue
        if str(path.relative_to(bundle)) not in binaries:
            continue
        name = path.relative_to(bundle)
        if tool("lipo", "-archs", str(path)).split() != ["arm64"]:
            raise ValueError(f"{name} must contain exactly the arm64 architecture")
        loads = tool("otool", "-l", str(path))
        minimums = re.findall(r"cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (\S+)\s+minos ([\d.]+)", loads)
        if len(minimums) != 1 or minimums[0][0] not in ("1", "MACOS"):
            raise ValueError(f"{name} has no unique macOS deployment target")
        minimum = version(minimums[0][1])
        highest = max(highest, minimum)
        if limit is not None and minimum > limit:
            raise ValueError(f"{name} requires macOS {minimums[0][1]} (release target is 14.0)")
        rpaths = re.findall(r"cmd LC_RPATH\s+cmdsize \d+\s+path (.*?) \(offset", loads)

        def relative(value):
            if value == "@loader_path" or value.startswith("@loader_path/"):
                return (path.parent / value.removeprefix("@loader_path").lstrip("/")).resolve()
            if value == "@executable_path" or value.startswith("@executable_path/"):
                # All executable roots in this bundle are lipo-checked independently.
                return (path.parent / value.removeprefix("@executable_path").lstrip("/")).resolve()
            raise ValueError(f"{name}: unsupported bundle path {value}")

        for rp in rpaths:
            if rp.rstrip("/") == "/usr/lib/swift" or rp.startswith(SYSTEM_PREFIXES):
                continue
            resolved = relative(rp)
            if not resolved.is_relative_to(bundle) or not resolved.is_dir():
                raise ValueError(f"{name}: invalid rpath {rp}")
        ids = re.findall(r"cmd LC_ID_DYLIB\s+cmdsize \d+\s+name (.*?) \(offset", loads)
        for dep in re.findall(r"cmd LC_(?:LOAD|LOAD_WEAK|REEXPORT|LOAD_UPWARD)_DYLIB\s+cmdsize \d+\s+name (.*?) \(offset", loads):
            if dep in ids or dep.startswith(SYSTEM_PREFIXES):
                continue
            if dep.startswith("@rpath/"):
                candidates = [relative(rp) / dep.removeprefix("@rpath/") for rp in rpaths if rp.startswith("@")]
            else:
                candidates = [relative(dep)]
            if not any(str(p.resolve().relative_to(bundle)) in binaries
                       for p in candidates if p.resolve().is_relative_to(bundle)):
                raise ValueError(f"{name}: unresolved Mach-O dependency {dep}")
    expected = {"Contents/MacOS/SimpleMacAI", "Contents/Helpers/zerostack",
                "Contents/Helpers/oxil-server", "Contents/Resources/mlx/libmlx.dylib",
                "Contents/Resources/mlx/libjaccl.dylib"}
    if not expected <= binaries:
        raise ValueError(f"Missing Mach-O files: {sorted(expected - binaries)}")
    metal = bundle / "Contents/Resources/mlx/mlx.metallib"
    with metal.open("rb") as asset:
        if asset.read(4) != b"MTLB":
            raise ValueError("Missing or invalid MLX Metal library")
    return ".".join(map(str, highest))


def mach_files(bundle):
    return {str(path.relative_to(bundle)) for path in bundle.rglob("*")
            if path.is_file() and "Mach-O" in tool("file", "-b", str(path))}


if __name__ == "__main__":
    try:
        bundle = Path(sys.argv[1])
        local = sys.argv[2:] == ["--local"]
        print(audit(bundle, None if local else (14, 0)))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"Package audit failed: {error}")
