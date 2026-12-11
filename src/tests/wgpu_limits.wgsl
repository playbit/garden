enable subgroups;
@group(0) @binding(0) var<storage, read> data: array<u32>;
@group(0) @binding(1) var<storage, read_write> sums: array<atomic<u32>>;
@compute @workgroup_size(256)
fn main(@builtin(workgroup_id) w: vec3<u32>, @builtin(local_invocation_index) i: u32, @builtin(subgroup_invocation_id) s: u32) {
    let base = w.x * 262144u;
    var sum = 0u;
    for (var k = 0u; k < 1024u; k++) {
        sum += data[base + k * 256u + i];
    }
    let total = subgroupAdd(sum);
    if (s == 0u) {
        atomicAdd(&sums[w.x], total);
    }
}
