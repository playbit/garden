import { readFileSync } from "node:fs";
import { bootArgs } from "./boot.mjs";

const [index, ...args] = process.argv.slice(2);
const words = args.filter(arg => arg.includes("="));
const names = args.filter(arg => !arg.includes("="));
console.log(bootArgs(names, words, readFileSync(index, "utf8")));
