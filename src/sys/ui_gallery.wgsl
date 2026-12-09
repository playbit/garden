// sys.ui_gallery's image as its own GPU device draws it
// (src/sys/ui_gallery.g, paint): red grows to the right and green
// downward, blue steps with each image, and squares of 16 pixels are
// darker in turn, the other ones in the next image. One triangle
// covers the target, and a fragment's position is its pixel's, from
// the top left. A channel is a whole number of 255 worked out in whole
// numbers, as the program's own fill works it out (fill), so the bytes
// read back are the bytes of that fill on every GPU.

struct Step {
    n: u32, // which image
    w: u32, // the image's size in pixels
    h: u32,
    pad: u32,
}

@group(0) @binding(0) var<uniform> step: Step;

@vertex
fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    let x = f32(i32(i & 1u) * 4 - 1);
    let y = f32(i32(i >> 1u) * 4 - 1);
    return vec4f(x, y, 0.0, 1.0);
}

@fragment
fn fs(@builtin(position) at: vec4f) -> @location(0) vec4f {
    let x = u32(at.x);
    let y = u32(at.y);
    let dark = (x / 16u + y / 16u + step.n) % 2u == 0u;
    let v = vec3u(x * 255u / (step.w - 1u), y * 255u / (step.h - 1u), step.n * 64u % 256u);
    let shaded = select(v, v * 3u / 4u, dark);
    return vec4f(vec3f(shaded) / 255.0, 1.0);
}
