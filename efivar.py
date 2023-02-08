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

max_variable_size = {
    131072: 8132,
    540672: 33732,
}

default_u1 = b'\xaaU'
default_u3 = b'\x00\x00\x00\x00' * 7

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

    def used(self) -> int:
        var_len = len(self.name.encode(encoding='utf-16le')) + 2 + len(self.data) + 60
        var_len += (-var_len) % 4
        return var_len


class EfiVarEditor:
    def __init__(self):
        self.header: bytes = b''
        self.tail: bytes = b''
        self.ovmf_size: int = 0
        self.max_variable_storage_size: int = 0
        self.max_variable_size: int = 0
        self.used_variable_size: int = 0
        self.vars: List[EfiVar] = []

    def read(self, data: bytes):
        vars_offset = 0x64
        self.header = data[:vars_offset]
        self.ovmf_size = struct.unpack('I', self.header[0x20:0x24])[0]
        assert self.ovmf_size == len(data)
        self.tail = data[tail_offset[self.ovmf_size]:]
        self.max_variable_storage_size = tail_offset[self.ovmf_size] - 0x1064
        self.max_variable_size = max_variable_size[self.ovmf_size]

        self.vars = []
        offset = vars_offset
        i = 0
        while True:
            u1 = data[offset:offset + 2]
            if u1 != default_u1:
                break
            offset += 2

            type1 = struct.unpack('H', data[offset:offset + 2])[0]
            offset += 2

            flag_attribute = struct.unpack('I', data[offset:offset + 4])[0]
            offset += 4

            u3 = data[offset:offset + 28]
            assert u3 == default_u3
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

            self.vars.append(EfiVar(name_s, uuid.UUID(bytes_le=guid), data_, type1, flag_attribute, u1, u3))
            i += 1
        self.used_variable_size = offset - vars_offset

    def dump(self) -> bytes:
        if len(self.header) != 0x64:
            raise SystemError("no data")
        dump_b = b''
        dump_b += self.header
        for i in range(len(self.vars)):
            var = self.vars[i]
            var_b = b''
            var_b += var.u1
            var_b += struct.pack('H', var.type1)
            var_b += struct.pack('I', var.flag_attribute)
            var_b += var.u3
            name_b = var.name.encode(encoding='utf-16le') + b'\x00\x00'
            var_b += struct.pack('II', len(name_b), len(var.data))
            var_b += var.guid.bytes_le
            var_b += name_b
            var_b += var.data
            var_b += b'\xff' * ((-len(var_b)) % 4)

            dump_b += var_b
        dump_b += b'\xff' * (tail_offset[self.ovmf_size] - len(dump_b))
        dump_b += self.tail
        return dump_b

    def used(self) -> int:
        used = 0
        for i in range(len(self.vars)):
            used += self.vars[i].used()
        return used

    def tidy(self):
        self.used_variable_size = 0
        vars_new: List[EfiVar] = []
        for i in range(len(self.vars)):
            var = self.vars[i]
            if var.type1 == 60:
                continue
            vars_new.append(var)
            self.used_variable_size += var.used()
        self.vars = vars_new


def command_dump(args) -> int:
    editor = EfiVarEditor()
    data = open(args.file, 'rb').read()
    editor.read(data)
    editor_new = editor
    if args.template is not None:
        editor_new = EfiVarEditor()
        editor_new.read(open(args.template, 'rb').read())
        editor_new.vars = editor.vars
    data_dumped = editor_new.dump()
    sys.stdout.buffer.write(data_dumped)
    return 0


def command_check(args) -> int:
    editor = EfiVarEditor()
    data = open(args.file, 'rb').read()
    if args.quiet:
        try:
            editor.read(data)
            data_dumped = editor.dump()
        except Exception:
            return 8
        if data_dumped != data:
            return 8
        return 0
    editor.read(data)
    print("ovmf size:", editor.ovmf_size // 1024, 'kb')
    print("variables count:", len(editor.vars))
    print("max variables size:", editor.max_variable_size)
    print("variables storage size:", editor.max_variable_storage_size)
    print("used variables size:", editor.used_variable_size)
    print("used variables size evaluate:", editor.used())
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
        print("max variables size:", editor.max_variable_size)
        print("variables storage size:", editor.max_variable_storage_size)
        print("used variables size:", editor.used_variable_size)
    for i in range(len(editor.vars)):
        var = editor.vars[i]
        if not args.deleted and var.type1 == 60:
            continue
        if not args.all and not (var.flag_attribute & EFI_VARIABLE_RUNTIME_ACCESS):
            continue
        if var.type1 == 60:
            print("- ", end="")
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


def command_delete(args) -> int:
    editor = EfiVarEditor()
    data = open(args.file, 'rb').read()
    editor.read(data)
    for i in range(len(editor.vars)):
        var = editor.vars[i]
        if var.type1 == 60:
            continue
        if str(var.guid) == args.guid and var.name == args.name:
            var.type1 = 60
            open(args.file, 'wb').write(editor.dump())
            return 0
    print("no such variable:", args.guid, args.name, file=sys.stderr)
    return 6


def command_put(args) -> int:
    editor = EfiVarEditor()
    data = open(args.file, 'rb').read()
    editor.read(data)
    var_data = sys.stdin.buffer.read()
    put = False
    for i in range(len(editor.vars)):
        var = editor.vars[i]
        if str(var.guid) == args.guid and var.name == args.name:
            if var.type1 == 60:
                if var.data == var_data:
                    put = True
                    var.type1 = 63
            else:
                if put:
                    var.type1 = 60
                else:
                    if var.data == var_data:
                        put = True
                    else:
                        var.type1 = 60
    if not put:
        editor.vars.append(EfiVar(args.name, uuid.UUID(args.guid), var_data, 63, 7, default_u1, default_u3))
    open(args.file, 'wb').write(editor.dump())
    return 0


def command_tidy(args) -> int:
    editor = EfiVarEditor()
    data = open(args.file, 'rb').read()
    editor.read(data)
    editor.tidy()
    open(args.file, 'wb').write(editor.dump())
    return 6


def main() -> int:
    parser = argparse.ArgumentParser(description="edk2 ovmf variable file editor.")
    parser.add_argument('--file', '-f', type=str, help='edk2 ovmf variable file', required=True)

    subparsers = parser.add_subparsers(title='commands', dest='command', required=True)

    parser_check = subparsers.add_parser('check', help='check variable file')
    parser_check.add_argument('--quiet', '-q', action='store_const', const=True, help='quiet mode', default=False)

    parser_dump = subparsers.add_parser('dump', help='dump variable file')
    parser_dump.add_argument('--template', '-t', type=str, help='template edk2 ovmf variable file')

    parser_list = subparsers.add_parser('list', help='list all EFI variables')
    parser_list.add_argument('--all', '-a', action='store_const', const=True, help='show all variables', default=False)
    parser_list.add_argument('--deleted', '-d', action='store_const', const=True, help='show deleted variables', default=False)
    parser_list.add_argument('--no-header', '-n', action='store_const', const=True, help='no show header', default=False)

    parser_cat = subparsers.add_parser('cat', help='cat a variables')
    parser_cat.add_argument("guid", type=str)
    parser_cat.add_argument("name", type=str)

    parser_delete = subparsers.add_parser('delete', help='delete a variable')
    parser_delete.add_argument("guid", type=str)
    parser_delete.add_argument("name", type=str)

    parser_put = subparsers.add_parser('put', help='put a variable from stdin')
    parser_put.add_argument("guid", type=str)
    parser_put.add_argument("name", type=str)

    parser_tidy = subparsers.add_parser('tidy', help='tidy variables')

    args = parser.parse_args()

    return {
        "check": command_check,
        "dump": command_dump,
        "list": command_list,
        "cat": command_cat,
        "put": command_put,
        "delete": command_delete,
        "tidy": command_tidy,
    }[args.command](args)


if __name__ == "__main__":
    exit(main())
