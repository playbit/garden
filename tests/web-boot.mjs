import assert from "node:assert/strict";
import { readBase } from "../host/web/blob.js";
import { bootArgs } from "../host/web/boot.mjs";

const child = "/garden/_build/tests/stockkid.g.bin";
const parent = "/garden/_build/tests/stockparent.g.bin";
const init = "/garden/_build/apps/init.bin";
function check(options, manifest, needsInit) {
	const expected = [...options];
	if (needsInit) expected.push("first=1");
	// a line without init gives each cell Bedrock boots its part (run.sh)
	else if (!options.some(w => w.startsWith("first="))) expected.push("cellshare=2");
	expected.push("--", parent);
	if (needsInit) expected.push(init);
	assert.equal(bootArgs(["stockparent.g"], options, manifest), expected.join(" "));
}

check([`prog0=${child}`], child, true);
check([`prog0="${child}"`], child, true);
check([`"prog0=${child}"`], child, true);
check(['quiet prog0="/garden/a  b/../c  d"'], "/garden/c  d", true);
check([`other="text prog0=${child}"`], child, false);
check([`prog0='${child}'`], child, false);
check(["first=0", `prog0="${child}"`], child, false);
// no binaries is a root of the boot space, whose init gives the shares
assert.equal(bootArgs([], [], ""), "--");
assert.equal(bootArgs([], ["system=ab"], ""), "system=ab --");

assert.equal(readBase("https://storage.example/blobs/v1/"), "https://storage.example/blobs/v1");
for (const path of ["{release}", "<release>", '"release"', "%7Brelease%7D"]) {
    assert.throws(() => readBase("https://storage.example/" + path), /Invalid blob read base/);
}
