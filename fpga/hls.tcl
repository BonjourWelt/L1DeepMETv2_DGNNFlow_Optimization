# Optional generation of a reference kernel for cycle-level comparisons.
set root [file normalize [file join [file dirname [info script]] ..]]
cd [file join $root build]
set src [file normalize upstream/DGNNFlow_HW/src]
open_project -reset hls
set_top edge_conv_compute_kernel
add_files [file join $root fpga kernel.cpp] -cflags "-I\"$src\""
open_solution -reset native -flow_target vitis
set_part $::env(MET_PART)
create_clock -period $::env(MET_PERIOD_NS)
config_interface -m_axi_max_widen_bitwidth 512 -m_axi_alignment_byte_size 64
csynth_design
exit
