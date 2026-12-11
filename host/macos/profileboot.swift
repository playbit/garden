import Foundation

// A hash command reserves its packaged profile across several VM lifetimes.
// Ordinary launches share this gate and use garden.lock for VM ownership.
enum ProfileBoot {
    case ordinary, selection, child
}

func reserveProfileBoot(_ home: String, _ boot: ProfileBoot) throws -> Int32 {
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    let fd = open(home + "/garden.boot.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    if fd < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var lock = flock(l_start: 0, l_len: 0, l_pid: 0,
                     l_type: Int16(boot == .ordinary ? F_RDLCK : F_WRLCK), l_whence: Int16(SEEK_SET))
    if fcntl(fd, boot == .child ? F_GETLK : F_SETLK, &lock) < 0 {
        let error = errno
        close(fd)
        throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
    }
    if boot == .child && (lock.l_type != Int16(F_WRLCK) || lock.l_pid != getppid()) {
        close(fd)
        throw POSIXError(.ESTALE)
    }
    return fd
}
