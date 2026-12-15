#!/usr/bin/env python3
"""Unit checks for the volatile USB/IP SCSI disk image and BOT writes."""
import importlib.util
import pathlib
import struct
import unittest

MODULE_PATH = pathlib.Path(__file__).with_name("usbip-scsi-ramdisk.py")
SPEC = importlib.util.spec_from_file_location("usbip_scsi_ramdisk", MODULE_PATH)
SIM = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SIM)


class RamDiskImageTests(unittest.TestCase):
    def test_partition_and_fat16_boot_sector_are_consistent(self):
        disk = SIM.Disk()
        self.assertEqual(disk.data[510:512], b"\x55\xaa")
        entry = disk.data[446:462]
        self.assertEqual(entry[4], 0x06)
        self.assertEqual(struct.unpack_from("<II", entry, 8),
                         (SIM.PARTITION_START, SIM.PARTITION_BLOCKS))

        boot = disk.data[SIM.PARTITION_START * SIM.BLOCK:
                         (SIM.PARTITION_START + 1) * SIM.BLOCK]
        self.assertEqual(boot[510:512], b"\x55\xaa")
        self.assertEqual(struct.unpack_from("<H", boot, 11)[0], SIM.BLOCK)
        self.assertEqual(boot[13], 4)
        self.assertEqual(boot[54:62], b"FAT16   ")
        clusters = (SIM.PARTITION_BLOCKS - 1 - 2 * 32 - 32) // 4
        self.assertGreaterEqual(clusters, 4085)
        self.assertLess(clusters, 65525)

    def test_bot_write_read_round_trip_stays_in_memory(self):
        bot = SIM.BOT()
        payload = bytes((i % 251 for i in range(512)))
        lba = 3000
        cbw = bytearray(31)
        struct.pack_into("<IIIBBB", cbw, 0, 0x43425355, 42, len(payload), 0,
                         0, 10)
        cbw[15] = 0x2A
        struct.pack_into(">I", cbw, 17, lba)
        struct.pack_into(">H", cbw, 22, 1)
        bot.out(bytes(cbw))
        bot.out(payload)
        csw = bot.inp(13)
        self.assertEqual(struct.unpack_from("<I", csw)[0], 0x53425355)
        self.assertEqual(struct.unpack_from("<I", csw, 4)[0], 42)
        self.assertEqual(csw[12], 0)
        read_cdb = bytearray(10)
        read_cdb[0] = 0x28
        struct.pack_into(">I", read_cdb, 2, lba)
        struct.pack_into(">H", read_cdb, 7, 1)
        readback, status = bot.disk.command(read_cdb)
        self.assertEqual(status, 0)
        self.assertEqual(readback, payload)
        start = lba * SIM.BLOCK
        self.assertEqual(bytes(bot.disk.data[start:start + SIM.BLOCK]), payload)


if __name__ == "__main__":
    unittest.main()
