#pragma once
#include <vector>
#include <deque>
#include <iostream>
#include <fstream>
#include <array>
#include <algorithm>
#include <cstring>
#include <cstdint>
#include <string>
using namespace std;
using ll = long long;
static ll tick = 0;
#define CHECK(x)                                     \
  do {                                               \
    if (!(x)) {                                      \
      cerr << "FAIL @" << tick << " " << #x << endl; \
      exit(2);                                       \
    }                                                \
  } while (0)
double sc_time_stamp() { return 0; }
struct Burst {
  uint64_t a;
  unsigned left, sz, id;
  ll due;
};
struct Resp {
  unsigned id;
  ll due;
};
struct Axi {
  vector<uint8_t> mem;
  deque<Burst> rd, wr;
  deque<Resp> responses;
  bool stall = false, rheld = false, bheld = false, arheld = false, awheld = false, wheld = false;
  uint64_t rawa = 0, rawb = 0, wstrb = 0;
  unsigned alen = 0, blen = 0;
  array<uint32_t, 16> wd;
  ll ar = 0, aw = 0, rb = 0, wb = 0, bytes = 0, rbytes = 0, lastwrite = -1, firstwrite = -1;
  bool empty() { return rd.empty() && wr.empty() && responses.empty(); }
  void clear() {
    ar = aw = rb = wb = bytes = rbytes = 0;
    lastwrite = firstwrite = -1;
  }
  template <class T>
  void drive(T& t) {
    t.m_axi_mem_ARREADY = rd.size() < 32 && (!stall || tick % 7 >= 3);
    t.m_axi_mem_AWREADY = wr.size() < 32 && (!stall || tick % 13 >= 7);
    t.m_axi_mem_RVALID =
        !rd.empty() && rd.front().due <= tick && (rheld || !stall || tick % 11 > 3);
    t.m_axi_mem_WREADY = !wr.empty() && (!stall || tick % 9 > 4);
    t.m_axi_mem_BVALID =
        !responses.empty() && responses.front().due <= tick && (bheld || !stall || tick % 5 > 1);
    t.m_axi_mem_RRESP = 0;
    t.m_axi_mem_BRESP = 0;
    if constexpr (requires { t.m_axi_mem_BID; })
      t.m_axi_mem_BID = responses.empty() ? 0 : responses.front().id;
    if (t.m_axi_mem_RVALID) {
      auto& b = rd.front();
      t.m_axi_mem_RLAST = b.left == 1;
      if constexpr (requires { t.m_axi_mem_RID; }) t.m_axi_mem_RID = b.id;
      memcpy(&t.m_axi_mem_RDATA[0], mem.data() + (b.a & ~63ULL), 64);
    }
  }
  Burst req(uint64_t a, unsigned len, unsigned size, unsigned id) {
    CHECK(size <= 6);
    unsigned sz = 1u << size;
    uint64_t end = (a & ~uint64_t(sz - 1)) + (len + 1) * sz;
    CHECK(end <= mem.size() && end > a && a / 4096 == (end - 1) / 4096);
    return {a, len + 1, sz, id, tick + (stall ? 17 : 1)};
  }
  template <class T>
  void step(T& t) {
    if (arheld)
      CHECK(t.m_axi_mem_ARVALID && rawa == t.m_axi_mem_ARADDR && alen == t.m_axi_mem_ARLEN);
    if (awheld)
      CHECK(t.m_axi_mem_AWVALID && rawb == t.m_axi_mem_AWADDR && blen == t.m_axi_mem_AWLEN);
    if (wheld)
      CHECK(t.m_axi_mem_WVALID && wstrb == t.m_axi_mem_WSTRB &&
            !memcmp(wd.data(), &t.m_axi_mem_WDATA[0], 64));
    if ((arheld = t.m_axi_mem_ARVALID && !t.m_axi_mem_ARREADY)) {
      rawa = t.m_axi_mem_ARADDR;
      alen = t.m_axi_mem_ARLEN;
    }
    if ((awheld = t.m_axi_mem_AWVALID && !t.m_axi_mem_AWREADY)) {
      rawb = t.m_axi_mem_AWADDR;
      blen = t.m_axi_mem_AWLEN;
    }
    if ((wheld = t.m_axi_mem_WVALID && !t.m_axi_mem_WREADY)) {
      wstrb = t.m_axi_mem_WSTRB;
      memcpy(wd.data(), &t.m_axi_mem_WDATA[0], 64);
    }
    rheld = t.m_axi_mem_RVALID && !t.m_axi_mem_RREADY;
    bheld = t.m_axi_mem_BVALID && !t.m_axi_mem_BREADY;
    if (t.m_axi_mem_RVALID && t.m_axi_mem_RREADY) {
      auto& b = rd.front();
      rb++;
      rbytes += b.sz;
      b.a = (b.a & ~uint64_t(b.sz - 1)) + b.sz;
      if (!--b.left) rd.pop_front();
    }
    if (t.m_axi_mem_BVALID && t.m_axi_mem_BREADY) responses.pop_front();
    if (t.m_axi_mem_WVALID && t.m_axi_mem_WREADY) {
      auto& b = wr.front();
      CHECK((b.left == 1) == bool(t.m_axi_mem_WLAST));
      if (!wb++) firstwrite = tick;
      lastwrite = tick;
      auto end = (b.a & ~uint64_t(b.sz - 1)) + b.sz;
      for (int j = 0; j < 64; j++)
        if (t.m_axi_mem_WSTRB & (1ULL << j)) {
          auto p = (b.a & ~63ULL) + j;
          CHECK(p >= b.a && p < end);
          mem[p] = t.m_axi_mem_WDATA[j / 4] >> (8 * (j % 4));
          bytes++;
        }
      b.a = end;
      if (!--b.left) {
        responses.push_back({b.id, tick + (stall ? 13 : 1)});
        wr.pop_front();
      }
    }
    if (t.m_axi_mem_ARVALID && t.m_axi_mem_ARREADY) {
      CHECK(t.m_axi_mem_ARBURST == 1);
      unsigned id = 0;
      if constexpr (requires { t.m_axi_mem_ARID; }) id = t.m_axi_mem_ARID;
      rd.push_back(req(t.m_axi_mem_ARADDR, t.m_axi_mem_ARLEN, t.m_axi_mem_ARSIZE, id));
      ar++;
    }
    if (t.m_axi_mem_AWVALID && t.m_axi_mem_AWREADY) {
      CHECK(t.m_axi_mem_AWBURST == 1);
      unsigned id = 0;
      if constexpr (requires { t.m_axi_mem_AWID; }) id = t.m_axi_mem_AWID;
      wr.push_back(req(t.m_axi_mem_AWADDR, t.m_axi_mem_AWLEN, t.m_axi_mem_AWSIZE, id));
      aw++;
    }
  }
};
