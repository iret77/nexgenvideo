"""Run the shipped directory accounting code against real files; the app itself carries no probe."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SERVICE = ROOT / 'Sources/NexGenVideoBpyService/main.swift'
MONITOR = ROOT / 'Sources/BpyRuntimeProtocol/BpyHostMonitorProtocol.swift'
CHECKS = r'''
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func expect(_ condition: Bool, _ message: String) {
    if !condition { fail(message) }
}

func status(_ path: URL) -> stat {
    var value = stat()
    expect(lstat(path.path, &value) == 0, "Cannot read " + path.path)
    return value
}

func observe(_ value: stat, path: String?) -> BpyObservedVnode {
    .init(device: UInt64(UInt32(bitPattern: value.st_dev)), inode: UInt64(value.st_ino), links: UInt16(value.st_nlink),
          openFlags: 3, logical: Int64(value.st_size), blocks: Int64(value.st_blocks), path: path)
}

func create(_ name: String, files: [String: Int], folders: [String] = []) throws -> URL {
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).appendingPathComponent(name)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for folder in folders {
        try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
    }
    for (file, size) in files { try Data(repeating: 0xa5, count: size).write(to: root.appendingPathComponent(file)) }
    return root
}

let megabyte = 1_048_576
switch CommandLine.arguments[1] {
case "deletion":
    let root = try create("deletion", files: ["queued/inside.bin": 4_096, "retained.bin": 8_192], folders: ["queued"])
    let queued = root.appendingPathComponent("queued"), retained = root.appendingPathComponent("retained.bin")
    let baseline = try directorySnapshot([root], byteLimit: 1 << 30, fileLimit: 100)
    expect(baseline.files == 3 && baseline.limitReason == nil, "The baseline misses a file")
    let identity = vnodeIdentity(status(queued)), kept = vnodeIdentity(status(retained))
    var deleted = false, missing = 0
    let interrupted = try directorySnapshot([root], byteLimit: 1 << 30, fileLimit: 100, beforeResolve: { reference in
        guard reference.identity == identity else { return }
        try FileManager.default.removeItem(at: queued)
        deleted = true
    }, missingDirectory: { reference in if reference.identity == identity { missing += 1 } })
    expect(deleted && missing == 1, "The listed directory was not deleted before it was opened")
    expect(interrupted.files == 2 && interrupted.limitReason == nil, "The deletion changed the remaining count")
    expect(interrupted.resources[kept] == baseline.resources[kept] && interrupted.resources[kept]! >= 8_192,
           "The retained file lost its bytes")
    let after = try directoryUsage([root], byteLimit: 1 << 30, fileLimit: 100)
    expect(after.files == 1 && after.resources[identity] == nil, "The deleted directory is still counted")
case "byte-limit":
    let root = try create("bytes", files: ["a.bin": megabyte, "b.bin": megabyte])
    expect(try directoryUsage([root], byteLimit: UInt64(megabyte), fileLimit: 100).limitReason == "disk",
           "Too many bytes were accepted")
    expect(try directoryUsage([root], byteLimit: UInt64(4 * megabyte), fileLimit: 100).limitReason == nil,
           "Allowed bytes were refused")
case "file-limit":
    let root = try create("files", files: ["a": 1, "b": 1, "c": 1])
    expect(try directoryUsage([root], byteLimit: 1 << 30, fileLimit: 2).limitReason == "file-count",
           "Too many files were accepted")
    expect(try directoryUsage([root], byteLimit: 1 << 30, fileLimit: 3).limitReason == nil,
           "An allowed file count was refused")
case "unlinked":
    let root = try create("unlinked", files: ["held.bin": megabyte])
    let held = root.appendingPathComponent("held.bin")
    let descriptor = open(held.path, O_RDWR)
    expect(descriptor >= 0 && unlink(held.path) == 0, "Cannot hold a deleted file")
    var value = stat()
    expect(fstat(descriptor, &value) == 0 && value.st_nlink == 0, "The file is still linked")
    let used = try resourceUsage(roots: [root], observedVnodes: [observe(value, path: nil)],
                                 byteLimit: 1 << 30, fileLimit: 100)
    expect(used.bytes >= UInt64(megabyte) && used.files == 1, "A deleted open file is not counted")
    expect(try resourceUsage(roots: [root], observedVnodes: [observe(value, path: nil)],
                             byteLimit: UInt64(megabyte / 2), fileLimit: 100).limitReason == "disk",
           "A deleted open file escapes the limit")
case "linked":
    let root = try create("linked", files: ["inside.bin": megabyte])
    let other = try create("elsewhere", files: ["outside.bin": 1])
    let inside = try managedRootPaths([root])[0] + "/inside.bin"
    let named = try resourceUsage(roots: [root], observedVnodes: [], byteLimit: 1 << 30, fileLimit: 100)
    let open = try resourceUsage(roots: [root], observedVnodes: [observe(status(root.appendingPathComponent("inside.bin")), path: inside)],
                                 byteLimit: 1 << 30, fileLimit: 100)
    expect(open.bytes == named.bytes && open.files == named.files, "An open file in the job folder is counted twice")
    let outside = try managedRootPaths([other])[0] + "/outside.bin"
    do {
        _ = try resourceUsage(roots: [root], observedVnodes: [observe(status(other.appendingPathComponent("outside.bin")), path: outside)],
                              byteLimit: 1 << 30, fileLimit: 100)
        fail("A writable file outside the job folder was accepted")
    } catch let error as CocoaError { expect(error.code == .fileWriteNoPermission, "Unexpected refusal") }
default:
    fail("Unknown check")
}
'''


def section(path, start, end):
    text = path.read_text()
    if text.count(start) != 1 or end not in text.split(start, 1)[1]:
        raise AssertionError(f'{path.name} no longer contains {start!r} up to {end!r}')
    return start + text.split(start, 1)[1].split(end, 1)[0]


def program():
    return '\n'.join(['import Darwin', 'import Foundation',
                      section(MONITOR, 'public struct BpyObservedVnode', 'public struct BpyMonitorResponse'),
                      section(SERVICE, 'private struct DarwinAttrList', 'private extension NSLock'),
                      section(SERVICE, 'private struct DirectoryUsage', 'private func fingerprint('), CHECKS])


class DirectoryAccountingSourceTests(unittest.TestCase):
    def test_the_check_contains_the_accounting_code_the_service_runs(self):
        source, service = program(), SERVICE.read_text()
        for name in ('directoryDescriptor', 'directorySnapshot', 'directoryUsage', 'ownedRetainedVnodes', 'resourceUsage'):
            self.assertEqual(source.count(f'private func {name}('), 1)
        self.assertGreater(service.count('resourceUsage('), 1)


@unittest.skipUnless(sys.platform == 'darwin', 'The accounting code needs macOS file system calls')
class DirectoryAccountingTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.folder.cleanup)
        root = Path(cls.folder.name)
        (root / 'main.swift').write_text(program())
        cls.binary = root / 'accounting'
        result = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', root / 'main.swift', '-o', cls.binary],
                                stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=300)
        if result.returncode:
            raise AssertionError(result.stderr)

    def check(self, name):
        result = subprocess.run([self.binary, name, self.folder.name], stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_directory_deleted_during_accounting_keeps_the_rest_exact(self):
        self.check('deletion')

    def test_the_byte_limit_is_enforced(self):
        self.check('byte-limit')

    def test_the_file_limit_is_enforced(self):
        self.check('file-limit')

    def test_a_deleted_open_file_still_counts(self):
        self.check('unlinked')

    def test_open_files_count_once_and_writes_outside_are_refused(self):
        self.check('linked')


if __name__ == '__main__':
    unittest.main()
