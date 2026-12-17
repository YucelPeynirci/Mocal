// Spike (dev only, needs libmlx headers): can a GPU array be backed by a read-only file mapping without a copy?
// Usage: mmap_array_spike <file of at least 1 GiB>. Reads 1 GiB; do not scale it up with astype (that materializes a copy).
#include <mlx/mlx.h>
#include <mlx/allocator.h>
#include <sys/mman.h>
#include <fcntl.h>
#include <unistd.h>
#include <mach/mach.h>
#include <cstdio>
#include <cstdlib>
namespace mx = mlx::core;

static void stats(const char* tag) {
  vm_statistics64_data_t v; mach_msg_type_number_t c = HOST_VM_INFO64_COUNT;
  host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&v, &c);
  task_vm_info_data_t t; mach_msg_type_number_t tc = TASK_VM_INFO_COUNT;
  task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&t, &tc);
  double g = 1.0 / (1 << 30); double p = 16384.0;
  printf("%-28s footprint %.2f GiB  resident %.2f GiB | system wired %.2f  filecache(purgeable+ext) %.2f  free %.2f GiB\n",
         tag, t.phys_footprint * g, t.resident_size * g, v.wire_count * p * g, v.external_page_count * p * g, v.free_count * p * g);
}

int main(int argc, char** argv) {
  const char* path = argv[1];
  int fd = open(path, O_RDONLY);
  size_t len = (size_t)1 << 30;
  stats("start");
  void* base = mmap(nullptr, len, PROT_READ, MAP_PRIVATE, fd, 0);
  if (base == MAP_FAILED) { perror("mmap"); return 1; }
  stats("mapped (untouched)");
  int rows = len / 4096;
  mx::array w(base, {rows, 4096}, mx::uint8, [](void*) {});
  stats("array created");
  // GPU read of a few rows only (like a routed expert), then of everything
  auto idx = mx::array({7, 1000, 90000}, {3}, mx::int32);
  auto few = mx::sum(mx::take(w, idx, 0));
  mx::eval(few);
  printf("sum of 3 rows = %u\n", few.item<uint32_t>());
  stats("after reading 3 rows");
  auto all = mx::sum(w);  // streams everything
  mx::eval(all);
  stats("after reading all");
  mx::clear_cache();
  stats("after clear_cache");
  madvise(base, len, MADV_DONTNEED);
  stats("after madvise DONTNEED");
  auto few2 = mx::sum(mx::take(w, idx, 0));
  mx::eval(few2);
  printf("sum again = %u (must equal first)\n", few2.item<uint32_t>());
  stats("after re-read 3 rows");
  return 0;
}
