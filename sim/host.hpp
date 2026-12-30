#pragma once
#include <array>
#include <cstdint>
#include <vector>
// Encode an already quantized event, in destination order.
// Each word has two 9-bit source IDs and an end-of-destination flag.
// The caller supplies event_end for the last word. Reject overflows
// before packing fields into the AXI payload.
inline std::vector<uint64_t> make_rows(const std::vector<std::array<int, 11>>& x,
                                       std::vector<int>& pairs) {
  const int n = int(x.size());
  std::vector<std::vector<int>> in(n);
  for (int u = 0; u < n; u++)
    for (int v = u + 1; v < n; v++) {
      int64_t a = x[u][3] - x[v][3], b = x[u][4] - x[v][4];
      if (a * a + b * b <= 167772) {
        pairs.push_back(512 * u + v);
        in[u].push_back(v);
        in[v].push_back(u);
      }
    }
  std::vector<uint64_t> out;
  for (auto& row : in) {
    size_t i = 0;
    do {
      uint64_t word = 0;
      for (int j = 0; j < 2; j++) word |= uint64_t(i < row.size() ? row[i++] : 511) << (9 * j);
      out.push_back(word | (uint64_t(i == row.size()) << 18));
    } while (i < row.size());
  }
  return out;
}
