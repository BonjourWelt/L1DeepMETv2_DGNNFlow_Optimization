"""Command-line interface for the node-projection experiment."""
import argparse
import math
import os
import subprocess
from pathlib import Path

from tools.build import BUILD, ROOT, build, executable
from tools.inputs import fetch, verify
from tools.prepare import initialise, prepare
from tools.replay import replay


def jobs(value):
    n = int(value)
    if n < 1:
        raise argparse.ArgumentTypeError("Use at least one job")
    return n


def vendor(args):
    if not args.part.strip() or not math.isfinite(args.period_ns) or args.period_ns <= 0:
        raise SystemExit("Specify a target part and a positive finite clock period.")
    env = dict(os.environ, MET_PART=args.part, MET_PERIOD_NS=str(args.period_ns))
    if args.command == "hls":
        verify(baseline=True)
        cmd = [executable("vitis-run"), "--mode", "hls", "--tcl", ROOT / "fpga/hls.tcl"]
    else:
        if args.design == "projection":
            initialise()
        if args.design == "baseline" and args.hints:
            raise SystemExit("--hints applies to the projection RTL only")
        env.update(MET_DESIGN=args.design, MET_HINTS=str(int(args.hints)))
        cmd = [executable("vivado"), "-mode", "batch", "-source", ROOT / "fpga/synth.tcl"]
    BUILD.mkdir(exist_ok=True)
    subprocess.run(cmd, cwd=BUILD, env=env, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    p = commands.add_parser("fetch", help="Verify and cache upstream inputs in build/")
    p.add_argument("--upstream", type=Path, help="Read from a local DGNNFlow checkout")
    p.add_argument("--baseline", action="store_true", help="Include the HLS kernel sources")
    p.add_argument("--events", action="store_true", help="Fetch the TTbar archive as well")
    p.add_argument("--archive", type=Path, help="Use this local processed.tar.gz instead")
    p.set_defaults(func=fetch)
    p = commands.add_parser("prepare", help="Generate ROMs and event vectors")
    p.add_argument("sample", choices=("smoke", "paired", "full"))
    p.set_defaults(func=lambda a: prepare(a.sample))
    p = commands.add_parser("build", help="Compile a C++/Verilator simulator")
    p.add_argument("design", choices=("projection", "baseline"))
    p.add_argument("-j", "--jobs", type=jobs, default=2)
    p.set_defaults(func=lambda a: build(a.design, a.jobs))
    p = commands.add_parser("replay", help="Validate RTL and report cycle counts")
    p.add_argument("sample", choices=("smoke", "paired", "full"))
    p.add_argument("--baseline", action="store_true", help="Compare the paired graphs to HLS")
    p.add_argument("--stress", action="store_true", help="Inject AXI stalls and page crossings")
    p.add_argument("-j", "--jobs", type=jobs, default=1, help="Independent simulations in parallel")
    p.set_defaults(func=replay)
    p = commands.add_parser("evaluate", help="Evaluate MET with optional paired intervals")
    p.add_argument("--limit", type=jobs, help="First N events for a short functional check")
    p.add_argument("--bootstrap", type=int, default=0, help="Number of paired resamples")
    p.set_defaults(func=evaluate)
    for name in ("hls", "synth"):
        p = commands.add_parser(name, help="Optional vendor flow with an explicit part and period")
        p.add_argument("--part", required=True)
        p.add_argument("--period-ns", type=float, required=True)
        if name == "synth":
            p.add_argument("design", choices=("projection", "baseline"))
            p.add_argument("--hints", action="store_true", help="Opt into synthesis attributes")
        p.set_defaults(func=vendor)
    args = parser.parse_args()
    args.func(args)


def evaluate(args):
    from tools.evaluate import evaluate as run
    run(args)


if __name__ == "__main__":
    main()
