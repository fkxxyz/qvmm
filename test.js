#!/bin/node

import { readFileSync } from "node:fs";
import { QemuVM, Sudo, parsePgrepOutput } from "./qemu_vm_mgr.js";

let defaultSchemeFile = "../schemes/vm_box_system_debian.json";
let scheme = JSON.parse(readFileSync(defaultSchemeFile));
let m = new QemuVM(scheme);
m.runVM("test1");

// (async () => {
//   let sudo = new Sudo();
//   await sudo.ask();
//   sudo.spawn("fdisk", ["-l"]);
// })();

// parsePgrepOutput("Xorg");
