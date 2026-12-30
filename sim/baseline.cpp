#include "Vobserve.h"
#include "axi.hpp"
Axi a;
static ll firstAR = -1, lastB = -1;
constexpr int O = 32768, X = 2 * O, E = 3 * O;
int cycle(Vobserve& t) {
  t.ap_clk = 0;
  a.drive(t);
  t.eval();
  int h = t.probes | ((t.s_axi_control_AWVALID && t.s_axi_control_AWREADY) << 8) |
          ((t.s_axi_control_WVALID && t.s_axi_control_WREADY) << 9) |
          ((t.s_axi_control_BVALID && t.s_axi_control_BREADY) << 10);
  if (h & 1024) CHECK(t.s_axi_control_BRESP == 0);
  if (t.m_axi_mem_ARVALID && t.m_axi_mem_ARREADY) {
    CHECK(t.m_axi_mem_ARADDR >= X);
    if (firstAR < 0) firstAR = tick;
  }
  if (t.m_axi_mem_AWVALID && t.m_axi_mem_AWREADY)
    CHECK(t.m_axi_mem_AWADDR >= O && t.m_axi_mem_AWADDR < O + 800);
  if (t.m_axi_mem_BVALID && t.m_axi_mem_BREADY) lastB = tick;
  a.step(t);
  t.ap_clk = 1;
  t.eval();
  tick++;
  return h;
}
void ctrl(Vobserve& t, unsigned addr, unsigned val, bool launch = false) {
  t.s_axi_control_AWADDR = addr;
  t.s_axi_control_WDATA = val;
  t.s_axi_control_AWVALID = t.s_axi_control_WVALID = 1;
  for (int i = 0; i < 64; i++) {
    int h = cycle(t);
    if (h & 256) t.s_axi_control_AWVALID = 0;
    if (h & 512) {
      t.s_axi_control_WVALID = 0;
      if (launch) return;
    }
    if (h & 1024) {
      CHECK(!t.s_axi_control_AWVALID && !t.s_axi_control_WVALID);
      return;
    }
  }
  CHECK(false);
}
int main(int argc, char** argv) {
  CHECK(argc >= 5);
  a.stall = string(argv[1]) == "odelay";
  a.mem.resize(26 * O);
  VerilatedContext context;
  context.threads(1);
  Vobserve t{&context};
  t.ap_rst_n = 0;
  t.s_axi_control_BREADY = 1;
  t.s_axi_control_WSTRB = 15;
  for (int i = 0; i < 12; i++) cycle(t);
  t.ap_rst_n = 1;
  for (int i = 0; i < 6; i++) cycle(t);
  ifstream weights(argv[4], ios::binary);
  CHECK(weights.read((char*)a.mem.data(), a.mem.size()));
  for (int i = 0; i < 25; i++) {
    ctrl(t, 40 + i * 12, (i + 1) * O);
    ctrl(t, 44 + i * 12, 0);
  }
  ifstream input(argv[2]);
  ofstream csv(argv[3]);
  CHECK(input && csv);
  csv << "event,N,E,cold,control,start,ar_start,first,w,b,done,ar,aw,rb,wb,read_size,written,load,"
         "graph,encode,conv0,conv1,mismatch\n";
  int n, e, num = 0;
  string key;
  while (input >> key >> n >> e) {
    CHECK(n > 0 && n <= 400 && e > 0 && e <= 3000);
    auto mem = a.mem.data();
    memset(mem + O, 0xa5, 3 * O);
    for (int j = 0; j < n * 8; j++) {
      int i;
      CHECK(input >> i);
      int16_t v = i;
      memcpy(mem + X + 2 * j, &v, 2);
    }
    for (int j = 0; j < e * 2; j++) {
      int i;
      CHECK(input >> i);
      memcpy(mem + E + 4 * j, &i, 4);
    }
    vector<int> gold(n);
    for (int& v : gold) CHECK(input >> v);
    for (int cold = (num == 0); cold >= 0; cold--) {
      memset(mem + O, 0xa5, 1024);
      a.clear();
      firstAR = lastB = -1;
      ll control = tick;
      if (num || !cold) ctrl(t, 0, 16);
      ctrl(t, 16, n);
      ctrl(t, 24, e);
      ctrl(t, 32, cold);
      ctrl(t, 0, 1, true);
      ll begin = tick, stages[5] = {};
      int prev = 0, conv = 0;
      for (;;) {
        int h = cycle(t);
        if (tick == begin + 1) CHECK(h & 1);
        for (int k = 0; k < 3; k++)
          if ((h & ~prev) & (16 << k)) stages[k] = tick - 1 - begin;
        if ((h & ~prev) & 128) {
          CHECK(conv < 2);
          stages[3 + conv++] = tick - 1 - begin;
        }
        prev = h;
        if (h & 2) break;
        if (tick - begin == 160000)
          cerr << "progress " << key << " " << a.rb << " " << a.wb << " " << conv << " " << h
               << endl;
        CHECK(tick - begin < 600000);
      }
      if (num < 2)
        cerr << key << " cold " << cold << " rb " << a.rb << " wb " << a.wb << " bytes " << a.bytes
             << " cycles " << tick - begin << " conv " << conv << endl;
      CHECK(a.empty() && conv == 2 && lastB >= a.lastwrite && a.bytes == n * 2);
      int bad = 0;
      for (int j = 0; j < n; j++) {
        uint16_t v;
        memcpy(&v, mem + O + 2 * j, 2);
        if (v != gold[j]) {
          if (bad < 3) cerr << "node " << j << " " << v << " vs " << gold[j] << endl;
          bad++;
        }
      }
      for (int j = 2 * n; j < 1024; j++) CHECK(mem[O + j] == 0xa5);
      csv << key << ',' << n << ',' << e << ',' << cold << ',' << control << ',' << begin << ','
          << firstAR << ',' << a.firstwrite << ',' << a.lastwrite << ',' << lastB << ',' << tick - 1
          << ',' << a.ar << ',' << a.aw << ',' << a.rb << ',' << a.wb << ',' << a.rbytes << ','
          << a.bytes;
      for (ll p : stages) csv << ',' << p;
      csv << ',' << bad << endl;
      CHECK(!bad);
    }
    num++;
    if (argc > 5 && num >= atoi(argv[5])) break;
  }
  CHECK(num);
  cout << "PASS " << num << " events, cold verified separately" << endl;
}
