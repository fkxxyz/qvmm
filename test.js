#!/bin/node

import { readFileSync } from "node:fs";
import { QemuVM, Sudo, parsePgrepOutput, QemuResource } from "./qemu_vm_mgr.js";
import program from "commander";



let defaultSchemeFile = "../cache/vm_box_system_debian.json";
let scheme = JSON.parse(readFileSync(defaultSchemeFile));
(async () => {
  let resource = new QemuResource(scheme.path, "http://127.0.0.1")
  await resource.init()

  let m = new QemuVM(scheme);
  m.runVM("test1");
})()

// (async () => {
//   let sudo = new Sudo();
//   await sudo.ask();
//   sudo.spawn("fdisk", ["-l"]);
// })();

// parsePgrepOutput("Xorg");
