#!/bin/node
import fs from "node:fs";
import { spawn, spawnSync } from "node:child_process";
import path from "node:path";
import inquirer from "inquirer";
import https from "node:https";
import http from "node:http";
import lz4 from "lz4";

/**
 * 提供一个执行 Sudo 的类
 */
export class Sudo {
  constructor() {
    this.password = null;
  }

  noEmpty(value) {
    if (value.length == 0) {
      return "密码不能为空";
    }

    // let s = spawnSync("sudo", ["-S", "ls"], {
    //   stdio: ["inherit", "ignore", "ignore"],
    //   input: value + "\n",
    //   timeout: 60,
    // });
    // if (s.status != 0) {
    //   return "密码不正确";
    // }
    return true;
  }

  /**
   * 询问用户输入密码
   */
  ask() {
    return inquirer
      .prompt([
        {
          type: "password",
          name: "password",
          mask: "*",
          message: "请输入密码: ",
          validate: this.noEmpty,
        },
      ])
      .then((answer) => {
        this.password = answer.password;
      });
  }

  spawn(command, args) {
    let sudoArgs = ["-S", command, ...args];
    let child = spawn("sudo", sudoArgs, {
      stdio: ["pipe", "inherit", "inherit"],
    });
    child.stdin.write(this.password + "\n");
    return child;
  }
}

/**
 * 解析 pgrep -fa 输出
 */
export async function parsePgrepOutput(pattern) {
  let parse = function (line) {
    let arr = line.split(" ");
    let pid = arr[0];
    // 跳过 qemu 命令参数

    let res = {};
    let cmdLine = arr.slice(2).join(" ").split(/ -|^-/);
    cmdLine.forEach((arg) => {
      arg = arg.trim();
      if (arg == "") {
        return {};
      }

      let keyValues = arg.split(" ");
      let key, value;
      if (keyValues.length >= 2) {
        key = keyValues[0];
        value = keyValues.slice(1).join(" ");
      } else if (keyValues.length == 1) {
        key = keyValues[0];
      } else {
        key = arg;
      }

      res[key] = value;
    });

    res["pid"] = pid;
    return res;
  };

  return new Promise((resolve, reject) => {
    let p = spawn("pgrep", ["-fa", pattern]);
    p.stdout.on("data", (data) => {
      resolve(parse(data.toString()));
    });
    p.on("error", (code) => {
      reject(`解析 qemu 参数失败 ${code}`);
    });
  });
}

export class QemuResource {
  /**
   * diskDir qemu 磁盘存储路径，默认 ~/.local/share/lazycat/box-emulator
   * downloadUrl system-disk 下载路径
   */
  constructor(
    diskDir = "~/.local/share/lazycat/box-emulator",
    downloadUrl = "https://dl.lazycat.cloud/sdk/vm"
  ) {
    this.diskDir = diskDir;
    this.downloadUrl = downloadUrl;
  }

  async init() {
    fs.mkdirSync(this.diskDir, { recursive: true });
    await this.ensureSystemDisk();
  }

  /**
   * 确保 qemu 系统盘的镜像存在，如果不存在，将会从 downloadUrl 中下载
   */
  async ensureSystemDisk() {
    let systemDiskFile = path.join(this.diskDir, "disk-system.qcow2");
    try {
      fs.accessSync(systemDiskFile);
      return;
    } catch {}

    await this.downloadSystemDisk();
  }

  showDownloadingProgress(received, total) {
    var percentage = ((received * 100) / total).toFixed(2);
    process.stdout.write("\r");
    process.stdout.write(
      percentage +
        "% | " +
        received +
        " bytes downloaded out of " +
        total +
        " bytes."
    );
  }

  downloadSystemDisk() {
    let tmpPath = path.join(this.diskDir, "disk-system.qcow2.tmp");
    let systemUrl = `${this.downloadUrl}/disk-system.qcow2.lz4`;
    const options = new URL(systemUrl);
    let request = systemUrl.startsWith("https") ? https.request : http.request;

    return new Promise((resolve, reject) => {
      const req = request(options, (res) => {
        if (res.statusCode != 200) {
          reject(`下载 ${systemUrl} 失败`);
          return;
        }

        let total = parseInt(res.headers["content-length"]);
        let recive = 0;
        res.on("data", (chunk) => {
          recive += chunk.length;
          this.showDownloadingProgress(recive, total);
        });

        let decoder = lz4.createDecoderStream();
        let outputFile = fs.createWriteStream(tmpPath, { flags: "w+" });
        res.pipe(decoder).pipe(outputFile);
        outputFile.on("error", reject);
        outputFile.on("finish", () => {
          fs.renameSync(tmpPath, path.join(this.diskDir, "disk-system.qcow2"));
          resolve();
        });
      });
      req.on("error", reject);
      req.end();
    });
  }
}

export class QemuVM {
  /**
   * @param {Object} scheme - 各个操作系统的配置文件.
   */
  constructor(scheme) {
    this.scheme = scheme;
  }

  /**
   * 运行一个指定的虚拟机.
   * @param {string} name - 盒子的名称.
   * @param {Object} option - 运行的参数.
   * @param {string} option.isoFile - boot from CDROM.
   * @param {boolean} option.redirect - redirect console to ttyS0.
   * @param {Number} option.memorySize - memory size.
   **/
  async runVM(name, option) {
    let vmDir = this.ensureVmDir(name);

    this.ensureVolumeDir(vmDir);

    await this.buildDisks(vmDir);

    let stdout = fs.openSync(path.join(vmDir, "stdout.log"), "a");
    let stderr = fs.openSync(path.join(vmDir, "stderr.log"), "a");

    let args = this.buildQemuArgs(name, vmDir);
    let p = spawn("qemu-system-x86_64", args, {
      stdio: ["ignore", stdout, stderr],
      detacked: true,
    });
    console.log("运行成功！");
    p.unref();
  }

  /**
   * 根据虚拟机名称确保缓存文件夹存在，返回对应的虚拟机缓存文件夹
   * TODO(luhuaei): 添加环境变量解析
   */
  ensureVmDir(name) {
    let vmDir = path.join(this.scheme.path, `vm-${name}`);
    fs.mkdirSync(vmDir, { recursive: true });
    return vmDir;
  }

  ensureVolumeDir(vmDir) {
    for (let key in this.scheme.volume) {
      let volumePath = this.scheme.volume[key];
      let bindPath = `${vmDir}/volume-${key}`;
      fs.mkdirSync(bindPath, { recursive: true });
    }
  }

  /**
   * 确保内核模块的磁盘的快照存在
   */
  ensureKernelSnapshot(vmDir) {
    let kernelImageName = "kernel-modules.ext4.qcow2";
    let snapshot = path.join(vmDir, kernelImageName);

    try {
      fs.accessSync(snapshot, fs.constants.F_OK);
      return;
    } catch {}

    console.log(`构建内核模块磁盘快照: ${snapshot}`);
    let baseImage = path.join(this.scheme.path, kernelImageName);
    let q = spawnSync(
      "qemu-img",
      ["create", "-f", "qcow2", "-b", baseImage, "-F", "qcow2", snapshot],
      { stdio: "inherit" }
    );
  }

  /**
   * 构建硬盘，从 scheme 中读取 disk 的配置信息，并构建。
   */
  async buildDisks(vmDir) {
    for (const diskInfo of this.scheme.disks) {
      let name = `disk-${diskInfo.id}.qcow2`;
      let diskPath = path.join(vmDir, name);

      try {
        fs.accessSync(diskPath, fs.constants.F_OK);
        continue;
      } catch {}

      if (diskInfo.system) {
        await this.buildSystemDisk(name, diskPath, diskInfo);
      } else {
        await this.buildDataDisk(name, diskPath, diskInfo);
      }
    }
  }

  async buildSystemDisk(name, diskPath, diskInfo) {
    console.log(`构建系统盘快照：${diskPath}`);
    let baseImage = path.join(this.scheme.path, name);
    return spawnSync(
      "qemu-img",
      ["create", "-f", "qcow2", "-b", baseImage, "-F", "qcow2", diskPath],
      { stdio: "inherit" }
    );
  }

  async buildDataDisk(name, diskPath, diskInfo) {
    console.log(`构建数据盘：${diskPath}`);
    return spawnSync(
      "qemu-img",
      ["create", "-f", "qcow2", diskPath, diskInfo.size],
      { stdio: "inherit" }
    );
  }

  findBIOS() {
    let includes = ["/usr/share/ovmf/x64/OVMF.fd", "/usr/share/ovmf/OVMF.fd"];
    for (let file of includes) {
      try {
        fs.accessSync(file, fs.constants.F_OK);
        return file;
      } catch {}
    }

    throw "找不到 ovmf 文件";
  }

  buildQemuArgs(name, vmDir) {
    let sshPort = 3434;
    let bios = this.findBIOS();
    // prettier-ignore
    let args = [
      "-name", `${this.scheme.name}-${this.scheme.uuid}-vm-${name}`,
      "-machine", "pc,accel=kvm",
      "-m", `${this.scheme.memory}`,
      "-smp", "4,sockets=4,cores=1,threads=1",
      "-bios", bios,
      "-device", "piix3-usb-uhci",
      "-vnc", `unix:${vmDir}/.vnc`,
      "-monitor", `unix:${vmDir}/.monitor,server,nowait`,
      "-serial", `unix:${vmDir}/.serial,server,nowait`,
      "-parallel", `unix:${vmDir}/.parallel,server,nowait`,
      "-netdev", `user,hostfwd=tcp::${sshPort}-:22,id=eth`,
      "-device", "virtio-net-pci,netdev=eth",
      "-chardev", "stdio,id=s1,signal=off",
      "-device", "isa-serial,chardev=s1",
    ]

    this.scheme.disks.forEach((diskInfo, index) => {
      let file = `file=${vmDir}/disk-${diskInfo.id}.qcow2,format=qcow2,index=${index},media=disk,if=virtio`;
      args.push("-drive", file);
    });

    Object.keys(this.scheme.volume).forEach((key) => {
      let volumePath = this.scheme.volume[key];
      let bindPath = `${vmDir}/volume-${key}`;
      args.push(
        "-virtfs",
        `local,path=${bindPath},mount_tag=id_2245023265ae4cf87d02c8b6,security_model=mapped-xattr,id=id_2245023265ae4cf87d02c8b6`
      );
    });

    return args;
  }

  /**
   * 删除虚拟盒子
   */
  deleteVM(name) {
    let vmDir = path.join(this.scheme.path, `vm-${name}`);
    return inquirer
      .prompt([
        {
          type: "confirm",
          name: "yesorno",
          message: `确定要删除 ${name} 盒子吗？`,
          default: false,
        },
      ])
      .then((answer) => {
        if (answer.yesorno) {
          fs.rmSync(vmDir, { recursive: true, force: true });
        }
        return;
      });
  }

  /**
   * 根据 scheme 中的 path 和 uuid
   */
  async status(name) {
    let pattern = `${this.scheme.name}-${this.scheme.uuid}-vm-${name}`;
    let res = await parsePgrepOutput(pattern);
    if (res.pid) {
      return "running";
    } else {
      return "stop";
    }
  }
}
