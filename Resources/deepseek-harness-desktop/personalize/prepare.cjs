#!/usr/bin/env node
"use strict";

// The HAP bundles node.bin, bash.bin, rg.bin and the dsh tree; run embedded dsh
// instead of a host Homebrew dsh binary.
const fs = require("node:fs");
const path = require("node:path");

const index = process.argv.indexOf("--request");
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write("deepseek prepare: missing --request\n");
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], "utf8"));
const appDir = path.join(request.output_tree, "resources", "resfile", "resources", "app");
fs.mkdirSync(appDir, { recursive: true });
fs.writeFileSync(path.join(appDir, "config.json"), JSON.stringify({ embedded: true }) + "\n");
