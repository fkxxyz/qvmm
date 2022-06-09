#!/bin/node

import { readFileSync } from "node:fs";
import { QemuVM, Sudo, parsePgrepOutput, QemuResource } from "./qemu_vm_mgr.js";
import program from "commander";
program.usage("<command> [options]");

let defaultSchemeFile = "../cache/vm_box_system_debian.json";
let scheme = JSON.parse(readFileSync(defaultSchemeFile));
(async () => {
  let resource = new QemuResource(scheme.path, "http://127.0.0.1");
  await resource.init();

  let m = new QemuVM(scheme);

  program
    .command("create <boxname>")
    .description("创建一个虚拟盒子")
    .action(async (boxname) => {
      await m.runVM(boxname);
    });

  program
    .command("delete <boxname>")
    .description("删除一个虚拟盒子")
    .action(async (boxname) => {
      await m.deleteVM(boxname);
    });

  program.parse(process.argv);
})();

// (async () => {
//   let sudo = new Sudo();
//   await sudo.ask();
//   sudo.spawn("fdisk", ["-l"]);
// })();

// parsePgrepOutput("Xorg");
