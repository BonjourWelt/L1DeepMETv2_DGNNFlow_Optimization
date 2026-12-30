#include "Vprojection_axi.h"
#include "axi.hpp"
#include "host.hpp"
struct Ev {
  int id, n, m, beats;
  unsigned src, dst;
  ll x = 0, y = 0;
  vector<array<int, 11>> data;
  vector<uint64_t> rows;
  ll cmd = -1, start = -1, graph = -1, last = -1, met = -1, w = -1, done = -1, ar = 0, rb = 0;
};
int main(int argc, char** argv) {
  CHECK(argc >= 4);
  string mode = argv[1];
  ifstream f(argv[2]);
  ofstream log(argv[3]);
  CHECK(f && log);
  CHECK(mode == "stress" || mode == "serial" || mode == "stream");
  Axi a;
  a.stall = mode == "stress";
  bool serial = mode == "serial";
  vector<Ev> v;
  for (;;) {
    Ev e;
    if (!(f >> e.id)) {
      CHECK(f.eof());
      break;
    }
    CHECK(f >> e.n >> e.m);
    CHECK(e.id == v.size() && e.n > 0 && e.n <= 400 && e.m >= 0 && e.m <= 1500);
    e.data.resize(e.n);
    for (auto& x : e.data) {
      for (auto& z : x) CHECK(f >> z);
      e.x -= 1LL * x[8] * x[10];
      e.y -= 1LL * x[9] * x[10];
    }
    vector<int> pairs;
    e.rows = make_rows(e.data, pairs);
    CHECK(pairs.size() == e.m);
    for (int j = 0, u, w; j < e.m; j++) {
      CHECK(f >> u >> w);
      CHECK(pairs[j] == 512 * u + w);
    }
    int size = 16 + 20 * e.n + 4 * e.rows.size();
    e.beats = (size + 63) / 64;
    e.src = (a.mem.size() + 63) & ~63U;
    if (a.stall) e.src = ((e.src + 4095) & ~4095U) + 4032;
    e.dst = e.src + e.beats * 64;
    a.mem.resize(e.dst + 64, 0xa5);
    auto p = &a.mem[e.src];
    memset(p, 0, e.beats * 64);
    auto put = [&](uint32_t u) {
      memcpy(p, &u, 4);
      p += 4;
    };
    put(e.id);
    put(e.n);
    put(e.rows.size());
    put(0);
    for (auto& x : e.data) {
      for (int i = 0; i < 3; i++) put((x[2 * i] & 65535) | (unsigned(x[2 * i + 1]) << 16));
      uint64_t high = (x[6] + 8 * x[7]) | ((x[8] & 0xfffffULL) << 6) | ((x[9] & 0xfffffULL) << 26);
      put(high);
      put(high >> 32);
    }
    for (auto r : e.rows) put(r);
    CHECK(p == a.mem.data() + e.src + size);
    v.push_back(move(e));
    if (argc > 4 && v.size() == atoi(argv[4])) break;
  }
  CHECK(v.size());
  log << "idx,N,E,rows,beats,ar,rb,cmd,start,graph,last,met,w,done,mx,my\n";
  VerilatedContext context;
  context.threads(1);
  Vprojection_axi t{&context};
  int n = v.size(), in = 0, fi = 0, g = 0, tr = 0, ti = 0, td = 0, ni = 0, got = 0, mout = 0,
      wr = 0, aw = 0;
  for (; tick < 200000000; tick++) {
    t.rst = tick < 6;
    t.clk = 0;
    t.cmd_valid = !t.rst && in < n && (!serial || in == got);
    if (in < n) {
      auto& e = v[in];
      t.cmd_src = e.src;
      t.cmd_dst = e.dst;
      t.cmd_beats = e.beats;
    }
    a.drive(t);
    t.eval();
    if (!t.rst) {
      CHECK(!t.fault);
      if (t.cmd_valid && t.cmd_ready) v.at(in++).cmd = tick;
      if (t.m_axi_mem_ARVALID && t.m_axi_mem_ARREADY) {
        auto& e = v.at(g);
        CHECK(t.m_axi_mem_ARSIZE == 6 && t.m_axi_mem_ARADDR == e.src + 64 * e.rb);
        e.ar++;
      }
      if (t.m_axi_mem_RVALID && t.m_axi_mem_RREADY) v.at(g).rb++;
      if (t.first_particle) v.at(fi++).start = tick;
      if (t.graph_done) {
        auto& e = v.at(g++);
        CHECK(e.rb == e.beats && e.start > e.cmd && tick - e.start + 1 >= e.n + e.rows.size());
        e.graph = tick;
      }
      if (t.trace_row) {
        auto& e = v.at(tr / 2);
        auto r = e.rows.at(ti++);
        CHECK((r & 0x3ffff) == t.trace_sources && td == t.trace_dst);
        td += r >> 18;
        if (ti == e.rows.size()) {
          CHECK(td == e.n);
          ti = td = 0;
          tr++;
        }
      }
      if (t.weight_valid) {
        auto& e = v.at(mout);
        CHECK(t.out_tag == e.id && t.node == ni && t.weight == e.data.at(ni)[10]);
        if (++ni == e.n) e.last = tick;
      }
      if (t.met_valid) {
        auto& e = v.at(mout++);
        CHECK(t.out_tag == e.id && ni == e.n && tick == e.last + 2);
        e.met = tick;
        ni = 0;
      }
      if (t.m_axi_mem_AWVALID && t.m_axi_mem_AWREADY) {
        CHECK(t.m_axi_mem_AWADDR == v.at(aw++).dst && t.m_axi_mem_AWLEN == 0 &&
              t.m_axi_mem_AWSIZE == 6);
      }
      if (t.m_axi_mem_WVALID && t.m_axi_mem_WREADY) {
        CHECK(t.m_axi_mem_WSTRB == 65535);
        v.at(wr++).w = tick;
      }
    }
    a.step(t);
    if (t.finished) {
      auto& e = v.at(got++);
      CHECK(t.finished_tag == e.id);
      e.done = tick;
      auto p = &a.mem[e.dst];
      unsigned tag;
      uint64_t x = 0, y = 0;
      memcpy(&tag, p, 4);
      memcpy(&x, p + 4, 6);
      memcpy(&y, p + 10, 6);
      CHECK(tag == e.id && x == (e.x & 0xffffffffffffULL) && y == (e.y & 0xffffffffffffULL));
      for (int j = 16; j < 64; j++) CHECK(p[j] == 0xa5);
      log << e.id << ',' << e.n << ',' << 2 * e.m << ',' << e.rows.size() << ',' << e.beats << ','
          << e.ar << ',' << e.rb << ',' << e.cmd << ',' << e.start << ',' << e.graph << ','
          << e.last << ',' << e.met << ',' << e.w << ',' << e.done << ',' << e.x << ',' << e.y
          << '\n';
      if (got == n) break;
    }
    t.clk = 1;
    t.eval();
  }
  CHECK(in == n && fi == n && g == n && tr == 2 * n && mout == n && wr == n && got == n &&
        a.empty() && a.bytes == 16 * n);
  cout << "PASS " << mode << " " << n << " AR " << a.ar << " R " << a.rb << " W " << a.wb << " end "
       << tick << endl;
}
