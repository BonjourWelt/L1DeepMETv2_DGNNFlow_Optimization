# Optional out-of-context synthesis. The caller supplies all target constraints.
set root [file normalize [file join [file dirname [info script]] ..]]
set design $::env(MET_DESIGN)
if {$design ni {baseline projection}} {error "Unknown design"}
set build [file join $root build]
set out [file join $build synthesis $design]
file mkdir $out
cd $out
create_project -in_memory -part $::env(MET_PART)
if {$design eq "projection"} {
    foreach f [glob [file join $build projection *.hex] [file join $build projection *.memh]] {
        file copy -force $f .
    }
    set sources [lsort [glob [file join $root rtl *.sv]]]
    read_verilog -sv $sources
} else {
    set src [file join $build hls native syn verilog]
    foreach f [glob -nocomplain [file join $src *.dat]] {file copy -force $f .}
    read_verilog [lsort [glob [file join $src *.v]]]
}
read_verilog -sv [file join $root fpga ${design}_fixture.sv]
read_xdc [file join $root fpga clock.xdc]
set opts [list -top fixture -mode out_of_context -flatten_hierarchy none -no_timing_driven]
if {$::env(MET_HINTS)} {lappend opts -verilog_define MET_SYNTHESIS_HINTS}
synth_design {*}$opts
source [file join $root fpga boundary.tcl]
report_utilization -hierarchical -file hierarchy.rpt
report_timing_summary -delay_type max -file timing.rpt
exit
