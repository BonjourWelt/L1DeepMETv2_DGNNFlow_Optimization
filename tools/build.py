"""Compile a Verilator model and link the corresponding AXI testbench."""
import os
from pathlib import Path
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build"
HLS = BUILD / "hls/native/syn/verilog"
KERNEL = "edge_conv_compute_kernel"


def executable(*names):
    for name in names:
        path = shutil.which(name)
        if path:
            return path
    raise SystemExit("Add to PATH: " + " or ".join(names))


def observer(directory):
    """Expose start, done and stage boundaries without modifying the HLS kernel."""
    source = (directory / (KERNEL + ".v")).read_text()
    widths = {name: int(a) // int(b or 1) for name, a, b in re.findall(
        r"^parameter\s+(C_\w+_WIDTH)\s*=\s*\(?(\d+)(?:\s*/\s*(\d+))?\)?;", source, re.M)}
    if widths.get("C_M_AXI_MEM_DATA_WIDTH") != 512:
        raise ValueError("Expected Vitis kernel RTL with a single 512-bit memory port")
    ports = []
    for direction, size, name in re.findall(
            r"^(input|output)\s+(?:\[([^\]]+)\]\s*)?(\w+);", source, re.M):
        for token, width in widths.items():
            size = size.replace(token, str(width))
        ports.append(direction + " " + (f"[{size}] " if size else "") + name)
    taps = ["ap_start", "ap_done", "ap_ready", "ap_idle"]
    for stage in ["load_weights", "load_graph", "load_input_node_embeddings",
                  "edge_convolution_layer"]:
        signals = set(re.findall(r"\bgrp_" + stage + r"_fu_\d+_ap_done\b", source))
        if len(signals) != 1:
            raise ValueError(f"Check Vitis 2026.1 probe naming for {stage}")
        taps.append(signals.pop())
    ports.append("output [7:0] probes")
    pins = ",\n".join(ports)
    probes = ", ".join("dut." + key for key in reversed(taps))
    return (f"module observe(\n{pins});\n{KERNEL} dut(.*);\n"
            f"assign probes = {{{probes}}};\nendmodule\n")


def simulator(design):
    return BUILD / design / ("simulate.exe" if os.name == "nt" else "simulate")


def build(design, jobs):
    work = BUILD / design
    work.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    verilator = executable("verilator_bin", "verilator")
    prefix = Path(verilator).resolve().parents[1]
    runtime = env.get("VERILATOR_ROOT")
    if not runtime and (prefix / "share/verilator/include/verilated.cpp").exists():
        runtime = prefix / "share/verilator"
    if not runtime:
        settings = subprocess.check_output([verilator, "-V"], text=True)
        runtime = re.search(r"VERILATOR_ROOT\s*=\s*(\S+)", settings)[1]
    env["VERILATOR_ROOT"] = Path(runtime).as_posix()
    inc = Path(runtime) / "include"
    if os.name == "nt":
        shell = prefix.parent / "usr/bin"
        if shell.is_dir():
            env["PATH"] += os.pathsep + str(shell)
    make = executable("mingw32-make", "make")
    cxx = executable(env.get("CXX", "g++"))
    if design == "baseline":
        if not (HLS / (KERNEL + ".v")).is_file():
            raise SystemExit("Missing baseline RTL. See python run.py hls --help for the generation options.")
        top = "observe"
        (work / "observe.sv").write_text(observer(HLS))
        for f in HLS.glob("*.dat"):
            shutil.copyfile(f, work / f.name)
        options = ["--no-timing", "-Wno-STMTDLY", "-Wno-UNOPTFLAT", "--output-split",
                   "16000", "observe.sv", *sorted(HLS.glob("*.v"))]
    else:
        top = "projection_axi"
        options = sorted((ROOT / "rtl").glob("*.sv"))
    model = "V" + top

    def run(*cmd):
        subprocess.run([str(s) for s in cmd], cwd=work, env=env, check=True)

    run(verilator, "--cc", "--top-module", top, "--Mdir", "obj", "-Wno-fatal",
        "-Wno-WIDTH", *options)
    run(make, "-C", "obj", "-f", model + ".mk", "-j", jobs, "OPT_FAST=-O2",
        "OPT_SLOW=-O0", model + "__ALL.a")
    run(cxx, "-std=c++20", "-O2", "-pthread", "-Iobj", "-I" + str(inc),
        "-I" + str(inc / "vltstd"), ROOT / "sim" / (design + ".cpp"),
        "obj/" + model + "__ALL.a", inc / "verilated.cpp", inc / "verilated_threads.cpp",
        "-o", simulator(design))
    print("Built", simulator(design))
