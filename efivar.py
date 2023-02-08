#!/usr/bin/env python3
# -*- encoding:utf-8 -*-

import argparse
import struct
import sys
import uuid
from typing import List

tail_offset = {
    131072: 0x0000f000,
    540672: 0x00041000,
}

EFI_VARIABLE_NON_VOLATILE = 0x00000001
EFI_VARIABLE_BOOTSERVICE_ACCESS = 0x00000002
EFI_VARIABLE_RUNTIME_ACCESS = 0x00000004
EFI_VARIABLE_HARDWARE_ERROR_RECORD = 0x00000008
EFI_VARIABLE_AUTHENTICATED_WRITE_ACCESS = 0x00000010
EFI_VARIABLE_TIME_BASED_AUTHENTICATED_WRITE_ACCESS = 0x00000020
EFI_VARIABLE_APPEND_WRITE = 0x00000040


class EfiVar:
    def __init__(self, name: str, guid: uuid.UUID, data: bytes, type1: int, flag_attribute: int, u1: bytes, u3: bytes):
        self.name: str = name
        self.guid: uuid.UUID = guid
        self.data: bytes = data
        self.type1: int = type1
        self.flag_attribute: int = flag_attribute
        self.u1: bytes = u1
        self.u3: bytes = u3
        pass


class EfiVarEditor:
    def __init__(self):
        self.header: bytes = b''
        self.tail: bytes = b''
        self.ovmf_size: int = 0
        self.vars: List[EfiVar] = []

    def read(self, data: bytes):
        vars_offset = 0x64
        self.header = data[:vars_offset]
        self.ovmf_size = struct.unpack('I', self.header[0x20:0x24])[0]
        self.tail = data[tail_offset[self.ovmf_size]:]

        self.vars = []
        offset = vars_offset
        i = 0
        while True:
            u1 = data[offset:offset + 2]
            if u1 != b'\xaaU':
                break
            offset += 2

            type1 = struct.unpack('H', data[offset:offset + 2])[0]
            offset += 2

            flag_attribute = struct.unpack('I', data[offset:offset + 4])[0]
            offset += 4

            u3 = data[offset:offset + 28]
            assert u3 == b'\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' \
                         b'\x00\x00\x00\x00\x00\x00'
            offset += 28

            name_size = struct.unpack('I', data[offset:offset + 4])[0]
            assert name_size <= 64
            offset += 4

            data_size = struct.unpack('I', data[offset:offset + 4])[0]
            offset += 4

            guid = data[offset:offset + 16]
            offset += 16

            name = data[offset:offset + name_size]
            offset += name_size

            data_ = data[offset:offset + data_size]
            offset += data_size

            offset += (-offset) % 4

            name_s = name.decode(encoding='utf-16le')
            name_s = name_s[:len(name_s) - 1]

            self.vars.append(EfiVar(name_s, uuid.UUID(bytes=guid), data_, type1, flag_attribute, u1, u3))

            i += 1

    def dump(self) -> bytes:
        if len(self.header) != 0x64:
            raise SystemError("no data")
        dump_b = b''
        dump_b += self.header
        for i in range(len(self.vars)):
            var_b = b''
            var_b += self.vars[i].u1
            var_b += struct.pack('H', self.vars[i].type1)
            var_b += struct.pack('I', self.vars[i].flag_attribute)
            var_b += self.vars[i].u3
            name_b = self.vars[i].name.encode(encoding='utf-16le') + b'\x00\x00'
            var_b += struct.pack('II', len(name_b), len(self.vars[i].data))
            var_b += self.vars[i].guid.bytes
            var_b += name_b
            var_b += self.vars[i].data
            var_b += b'\xff' * ((-len(var_b)) % 4)

            dump_b += var_b
        dump_b += b'\xff' * (tail_offset[self.ovmf_size] - len(dump_b))
        dump_b += self.tail
        return dump_b


def command_dump(args) -> int:
    editor = EfiVarEditor()
    data = open(args.file, 'rb').read()
    editor.read(data)
    data_dumped = editor.dump()
    sys.stdout.buffer.write(data_dumped)
    return 0


def command_check(args) -> int:
    editor = EfiVarEditor()
    data = open(args.file, 'rb').read()
    editor.read(data)
    print("ovmf size:", editor.ovmf_size // 1024, 'kb')
    print("variables count:", len(editor.vars))
    data_dumped = editor.dump()
    assert data_dumped == data
    return 0


def command_list(args) -> int:
    editor = EfiVarEditor()
    data = open(args.file, 'rb').read()
    editor.read(data)
    if not args.no_header:
        print("ovmf size:", editor.ovmf_size // 1024, 'kb')
        print("variables count:", len(editor.vars))
    for i in range(len(editor.vars)):
        var = editor.vars[i]
        if var.type1 == 60:
            continue
        if not args.all and not (var.flag_attribute & EFI_VARIABLE_RUNTIME_ACCESS):
            continue
        print(var.guid, var.flag_attribute, var.name, len(var.data))
    return 0


def command_cat(args) -> int:
    editor = EfiVarEditor()
    data = open(args.file, 'rb').read()
    editor.read(data)
    for i in range(len(editor.vars)):
        var = editor.vars[i]
        if var.type1 == 60:
            continue
        if str(var.guid) == args.guid and var.name == args.name:
            sys.stdout.buffer.write(var.data)
            return 0
    print("no such variable:", args.guid, args.name, file=sys.stderr)
    return 6


def main() -> int:
    parser = argparse.ArgumentParser(description="edk2 ovmf variable file editor.")
    parser.add_argument('--file', '-f', type=str, help='edk2 ovmf variable file', required=True)

    subparsers = parser.add_subparsers(title='commands', dest='command', required=True)

    # parser_check = subparsers.add_parser('check', help='check variable file')
    # parser_dump = subparsers.add_parser('dump', help='dump variable file')
    parser_list = subparsers.add_parser('list', help='list all EFI variables')
    parser_list.add_argument('--all', '-a', action='store_const', const=True, help='show all variables', default=False)
    parser_list.add_argument('--no-header', '-n', action='store_const', const=True, help='no show header', default=False)

    parser_cat = subparsers.add_parser('cat', help='cat a variables')
    parser_cat.add_argument("guid", type=str)
    parser_cat.add_argument("name", type=str)

    args = parser.parse_args()

    return {
        "check": command_check,
        "dump": command_dump,
        "list": command_list,
        "cat": command_cat,
    }[args.command](args)


if __name__ == "__main__":
    exit(main())
