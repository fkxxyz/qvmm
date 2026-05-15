#!/bin/bash
set -e

cmd_help(){
  printf 'Usage: %s COMMAND
Virtial machines manager.
Require the SCHEME variable, which is the path of the scheme file

Commands:
  scheme                print the scheme format help
  kernel                list supported kernels
  check                 check dependent commands

  build                 build system virtual disk image
  restore               restore all machines'"'"' system virtual disk image
  modify <command>      virtual system disks

  list                  list all virtial machines
  path <name>           get data path of the virtial machine
  create <name>         create a new virtial machine
  rename <name> <new name>         rename a virtial machine
  exist <name>          the virtial machine exists
  clear <name>          clear all virtual data disks
  fsck <name>           fsck all virtual data disks
  edit <name>           interactive edit data disks of the virtial machine
  remove <name>         remove a virtial machine

  run <name>            run the virtial machine
  pid <name>            get a virtial machine pid
  kill <name>           kill a virtial machine
  killall               kill all virtial machines

  vnc <name>            connect to virtial machine graphic gui by vnc
  mon <name>            connect to virtial machine monitor console
  ser <name>            connect to virtial machine serial console
  par <name>            connect to virtial machine parallel console

  efivar <command> <name>       efivar manager commands

  vncp <name> <ip>[:port]       proxy vnc socket to a host port

  ssh <name>            ssh to a virtial machine shell
  sftp <name>           sftp to box shell
  ssh_cmd <name>        ssh to execute a command
  ssh_cmd_t <name>      ssh to execute a command with tty
  stop <name>           stop a virtial machine
  stopall               stop all virtial machines
  chvt <name> <N>       send ctrl-alt-fN to a virtial machine

  ps                    list vm cpu/memory usage (qemu process)

  help
' "$0"
}
