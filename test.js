#!/bin/node

import { readFileSync } from "node:fs";
import { QemuVM, QemuResource } from "./qemu_vm_mgr.js";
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
    .command("start <boxname>")
    .description("启动一个虚拟盒子，如果不存在将会创建")
    .action(async (boxname) => {
      await m.runVM(boxname);
    });

  program
    .command("stop <boxname>")
    .description("停止一个虚拟盒子")
    .action(async (boxname) => {
      await m.stopVM(boxname);
    });

  program
    .command("delete <boxname>")
    .description("删除一个虚拟盒子")
    .action(async (boxname) => {
      await m.deleteVM(boxname);
    });

  program
    .command("info <boxname>")
    .description("获取一个虚拟盒子的信息")
    .action(async (boxname) => {
      let info = await m.infoVM(boxname);
      let keys = Object.keys(info);
      process.stdout.write(keys.join("\t") + "\n");
      keys.forEach((k) => {
        process.stdout.write(info[k] + "\t");
      });
      process.stdout.write("\n");
    });

  program.parse(process.argv);
})();
