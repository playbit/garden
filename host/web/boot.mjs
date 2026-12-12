// Bedrock opens catalog paths from the guest root.
function guestPath(path) {
	const parts = [];
	for (const part of path.split("/")) {
		if (part === "..") parts.pop();
		else if (part && part !== ".") parts.push(part);
	}
	return "/" + parts.join("/");
}

// Linux next_arg keeps quoted whitespace together and removes the outer
// quotes on a word or its value. Keep the original words for the guest.
function unquote(s) {
	return s.startsWith('"') ? s.slice(1, s.endsWith('"') ? -1 : undefined) : s;
}

// All web hosts boot the same packed image and use its executable manifests.
export function bootArgs(names, options, manifests) {
	const words = [...options];
	const parsed = (words.join(" ").match(/(?:[^" \t-\r]+|"[^"]*"?)+/g) || []).map(unquote);
	const paths = names
		.map(name => `/garden/_build/${name.includes("/") ? name : "tests/" + name}.bin`);
	const roles = parsed.some(w => /^(compositor|gateway|peer|replicator|gpu|source|home|quic|quic_client|gardenap|clipboard|fs|fsclient|vault)=/.test(w));
	const raw = parsed.some(w => /^(first|fork|snapshot|discard)=/.test(w));
	const programs = parsed.filter(w => /^prog\d+=/.test(w)).map(w => unquote(w.slice(w.indexOf("=") + 1)));
	const resources = new Set(manifests.split("\n"));
	if (roles || (!raw && [...paths, ...programs].some(path => resources.has(guestPath(path))))) {
		words.push(`first=${paths.length}`);
		paths.push("/garden/_build/apps/init.bin");
	} else if (paths.length > 0 && !parsed.some(w => /^(first|cellshare)=/.test(w))) {
		// A line of binaries without init: Bedrock boots its cells itself and
		// holds no fraction, so the line gives each the half init gives a
		// start that names none, as run.sh does (apps/init.c,
		// START_SHARE_PART). No binaries is a root of the boot space, whose
		// init gives the shares, and Bedrock refuses the word there.
		words.push("cellshare=2");
	}
	return [...words, "--", ...paths].join(" ");
}
