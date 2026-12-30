# The fixture pins are local test vectors, timed relative to the clock
# at their corresponding peripheral FF. DUT paths have real FF endpoints.
foreach {bus reg cmd} {stimulus launch set_input_delay observation capture set_output_delay} {
 set ports [get_ports $bus*]
 if {![llength $ports]} {error "Missing $bus"}
 foreach port $ports {
  set pin [get_pins -quiet [string map [list $bus ${reg}_reg] $port]/C]
  if {[llength $pin]!=1} {error "No clock reference for $port"}
  $cmd -clock clk -reference_pin $pin 0.5 $port
 }
 puts "Bound [llength $ports] $bus ports to local clock references"
}
