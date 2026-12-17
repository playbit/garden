import assert from "node:assert/strict";
import { InputHost } from "../host/web/input.js";

const canvas = new EventTarget();
canvas.style = {};
const packets = [];
const writer = { async write(bytes) { packets.push(bytes); } };
const vsock = { listen(port, accept) { accept({ writable: { getWriter: () => writer } }); } };
new InputHost({ canvas, vsock });
const named = 0x110000;

function key(type, code, key, metaKey) {
    const event = Object.assign(new Event(type, { cancelable: true }), {
        code, key, metaKey, location: 0, getModifierState: () => false,
    });
    const before = packets.length;
    canvas.dispatchEvent(event);
    if (packets.length === before) return [];
    assert.equal(packets.length, before + 1);
    const view = new DataView(packets.at(-1).buffer);
    const keys = [];
    let at = 0;
    for (; at < view.byteLength - 8; at += 52) {
        assert.equal(view.getUint16(at, true), 0x8001);
        keys.push([view.getUint16(at + 2, true), view.getInt32(at + 4, true), view.getUint32(at + 12, true)]);
    }
    assert.equal(at + 8, view.byteLength);
    assert.equal(view.getBigUint64(at, true), 0n);
    return keys;
}

// Two physical positions hold left Meta. ShiftLeft is a printable key
// whose release a Mac browser omits while Command is held.
assert.deepEqual(key("keydown", "CapsLock", "Meta", true), [[58, 1, named + 125]]);
assert.deepEqual(key("keydown", "ControlLeft", "Meta", true), [[29, 1, named + 125]]);
assert.deepEqual(key("keydown", "ShiftLeft", "b", true), [[42, 1, 98]]);
assert.deepEqual(key("keydown", "MetaLeft", "a", true), [[125, 1, 97]]);
assert.deepEqual(key("keyup", "MetaLeft", "a", true), [[125, 0, 97]]);
assert.deepEqual(key("keyup", "CapsLock", "Meta", true), [[58, 0, named + 125]]);
assert.deepEqual(key("keyup", "ControlLeft", "Meta", false), [[29, 0, named + 125], [42, 0, 98]]);
assert.deepEqual(key("keyup", "ShiftLeft", "b", false), []);
assert.deepEqual(key("keydown", "F13", "v", true), [[183, 1, 118]]);
assert.deepEqual(key("keyup", "F13", "F13", false), [[183, 0, 118]]);
assert.deepEqual(key("keydown", "F24", "F24", false), [[194, 1, named + 194]]);
assert.deepEqual(key("keyup", "F24", "F24", false), [[194, 0, named + 194]]);
assert.deepEqual(key("keydown", "Numpad1", "1", false), [[79, 1, 49]]);
assert.deepEqual(key("keyup", "Numpad1", "1", false), [[79, 0, 49]]);
console.log("web input: remapped, overlapping Meta keys and missing chord releases passed");

// Port coordinates span the full canvas, including fractional CSS pixels.
canvas.getBoundingClientRect = () => ({ left: 10, top: 20, width: 1280, height: 800 });
for (const [x, y] of [[0, 0], [960, 600], [960.5, 600.5], [1279.5, 799.5]]) {
    canvas.dispatchEvent(Object.assign(new Event("pointermove"), {
        buttons: 0, clientX: 10 + x, clientY: 20 + y,
    }));
    const view = new DataView(packets.at(-1).buffer);
    assert.equal(Math.round(view.getInt32(4, true) * 2560 / 32767), 2 * x);
    assert.equal(Math.round(view.getInt32(12, true) * 1600 / 32767), 2 * y);
}
console.log("web input: pointer round trips at 2x passed");
