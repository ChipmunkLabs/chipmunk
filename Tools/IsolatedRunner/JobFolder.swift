import Foundation
import Darwin

enum WorkerFailure: Error { case invalid, io, changed }

/// The job folder is a fresh app-sandbox-private disposable directory.
/// Source copies and readback are descriptor-relative and never follow links.
final class IsolatedJobFolder {
    let url: URL
    private let baseURL:URL
    private let baseFD:Int32
    private let baseDevice:dev_t
    private let baseInode:ino_t
    private let name:String
    private let fd: Int32
    private let device: dev_t
    private let inode: ino_t

    private static func openBase() throws -> (URL,Int32,stat) {
        let base=FileManager.default.temporaryDirectory.standardizedFileURL.appendingPathComponent("ChipmunkIsolatedJobs",isDirectory:true)
        if mkdir(base.path,0o700) != 0 && errno != EEXIST { throw WorkerFailure.io }
        let fd=open(base.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        var info=stat()
        guard fd>=0, fstat(fd,&info)==0,info.st_uid==geteuid(),info.st_mode&S_IFMT==S_IFDIR,
              info.st_mode & 0o077 == 0 else {
            if fd>=0 {close(fd)};throw WorkerFailure.io
        }
        return (base,fd,info)
    }

    init(id:UUID, existing:Bool=false) throws {
        let (parent,parentFD,parentInfo)=try Self.openBase()
        let component="job-"+id.uuidString.lowercased()
        if !existing && mkdirat(parentFD,component,0o700) != 0 {close(parentFD);throw WorkerFailure.io}
        let opened=openat(parentFD,component,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        var info=stat()
        guard opened>=0,fstat(opened,&info)==0,info.st_uid==geteuid(),
              info.st_mode&S_IFMT==S_IFDIR,info.st_mode&0o077==0,info.st_dev==parentInfo.st_dev else {
            if opened>=0{close(opened)}
            if !existing {_ = unlinkat(parentFD,component,AT_REMOVEDIR)}
            close(parentFD);throw WorkerFailure.io
        }
        baseURL=parent;baseFD=parentFD;baseDevice=parentInfo.st_dev;baseInode=parentInfo.st_ino;name=component
        url=parent.appendingPathComponent(component,isDirectory:true)
        fd=opened;device=info.st_dev;inode=info.st_ino
    }

    deinit {close(fd);close(baseFD)}

    private static func exactEntryName(_ entry: UnsafeMutablePointer<dirent>) -> String? {
        let bytes=withUnsafePointer(to:&entry.pointee.d_name){ptr in
            ptr.withMemoryRebound(to:UInt8.self,capacity:Int(MAXNAMLEN)+1){Array(UnsafeBufferPointer(start:$0,count:Int(entry.pointee.d_namlen)))}
        }
        let value=String(decoding:bytes,as:UTF8.self)
        return value.utf8.elementsEqual(bytes) ? value:nil
    }

    /// Only generated scratch job directories in the worker's private
    /// dedicated temp parent are eligible. Unknown/redirected entries stay
    /// untouched and block reuse until reviewed cleanup can be completed.
    static func cleanupAbandoned() -> Bool {
        guard let (_,parent,_) = try? openBase() else {return false}
        defer{close(parent)}
        let copied=fcntl(parent,F_DUPFD_CLOEXEC,3)
        guard copied>=0 else{return false}
        guard let names=fdopendir(copied) else{close(copied);return false}
        defer{closedir(names)}
        var ids:[UUID]=[]
        while true {
            errno=0
            guard let entry=readdir(names) else { if errno != 0{return false};break }
            guard let name=exactEntryName(entry) else{return false}
            if name=="."||name==".."{continue}
            guard name.hasPrefix("job-"),let id=UUID(uuidString:String(name.dropFirst(4))),
                  name=="job-"+id.uuidString.lowercased(),ids.count<128 else{return false}
            var info=stat()
            guard fstatat(parent,name,&info,AT_SYMLINK_NOFOLLOW)==0,info.st_mode&S_IFMT==S_IFDIR,
                  info.st_uid==geteuid(),info.st_mode&0o077==0 else{return false}
            ids.append(id)
        }
        for id in ids {
            guard let folder=try? IsolatedJobFolder(id:id,existing:true),folder.cleanup() else{return false}
        }
        return true
    }

    private func withParent<T>(_ path: String, create: Bool, body: (Int32,String) throws -> T) throws -> T {
        guard let components = IsolatedPythonLimits.safePathComponents(path) else { throw WorkerFailure.invalid }
        var current = fcntl(fd, F_DUPFD_CLOEXEC, 3)
        guard current >= 0 else { throw WorkerFailure.io }
        defer { close(current) }
        for component in components.dropLast() {
            if create && mkdirat(current, component, 0o700) != 0 && errno != EEXIST { throw WorkerFailure.io }
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw WorkerFailure.changed }
            var info = stat()
            guard fstat(next,&info)==0, info.st_uid == geteuid(), info.st_dev == device,
                  info.st_mode & S_IFMT == S_IFDIR else { close(next); throw WorkerFailure.changed }
            close(current);current=next
        }
        return try body(current,components.last!)
    }

    func write(_ file: IsolatedPythonFile) throws {
        guard file.valid else { throw WorkerFailure.invalid }
        try withParent(file.path, create: true) { parent, name in
            let out = openat(parent,name,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,0o600)
            guard out >= 0 else { throw WorkerFailure.io }
            defer { close(out) }
            try file.content.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let count = Darwin.write(out,raw.baseAddress!.advanced(by:offset),raw.count-offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw WorkerFailure.io }
                    offset += count
                }
            }
            guard fsync(out) == 0 else { throw WorkerFailure.io }
        }
    }

    func read(_ path: String) throws -> Data {
        try withParent(path, create: false) { parent,name in
            let input = openat(parent,name,O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard input >= 0 else { throw WorkerFailure.changed }
            defer { close(input) }
            var before = stat()
            guard fstat(input,&before)==0, before.st_mode & S_IFMT == S_IFREG,
                  before.st_nlink == 1, before.st_dev == device, before.st_uid == geteuid(),
                  before.st_size >= 0, before.st_size <= IsolatedPythonLimits.maximumFileBytes else { throw WorkerFailure.changed }
            var data=Data(), buffer=[UInt8](repeating:0,count:8192)
            while true {
                let count = Darwin.read(input,&buffer,buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { throw WorkerFailure.changed }
                if count == 0 { break }
                guard data.count <= IsolatedPythonLimits.maximumFileBytes-count else { throw WorkerFailure.changed }
                data.append(contentsOf:buffer.prefix(count))
            }
            var after=stat(), reachable=stat()
            guard fstat(input,&after)==0, fstatat(parent,name,&reachable,AT_SYMLINK_NOFOLLOW)==0,
                  after.st_dev==before.st_dev, after.st_ino==before.st_ino, after.st_nlink==1,
                  reachable.st_dev==before.st_dev, reachable.st_ino==before.st_ino,
                  reachable.st_mode & S_IFMT == S_IFREG, after.st_size==before.st_size,
                  after.st_mtimespec.tv_sec==before.st_mtimespec.tv_sec,
                  after.st_mtimespec.tv_nsec==before.st_mtimespec.tv_nsec,
                  after.st_ctimespec.tv_sec==before.st_ctimespec.tv_sec,
                  after.st_ctimespec.tv_nsec==before.st_ctimespec.tv_nsec,
                  data.count==Int(before.st_size) else { throw WorkerFailure.changed }
            return data
        }
    }

    func stillReachable() -> Bool {
        var parent=stat(),info=stat()
        return lstat(baseURL.path,&parent)==0 && parent.st_mode&S_IFMT==S_IFDIR &&
            parent.st_dev==baseDevice && parent.st_ino==baseInode &&
            fstatat(baseFD,name,&info,AT_SYMLINK_NOFOLLOW)==0 && info.st_mode&S_IFMT==S_IFDIR &&
            info.st_dev==device && info.st_ino==inode && info.st_uid==geteuid()
    }

    /// No child is running when called. Remove only the originally retained
    /// directory and its descendants, unlink symlinks instead of following.
    /// Bound enumeration so adversarial fixtures cannot cause unbounded work.
    func cleanup() -> Bool {
        guard stillReachable() else { return false }
        var budget=12_000
        func clear(_ directory: Int32, depth: Int) -> Bool {
            guard depth <= 24, let list = fdopendir(fcntl(directory,F_DUPFD_CLOEXEC,3)) else { return false }
            defer { closedir(list) }
            while true {
                errno=0
                guard let entry = readdir(list) else { return errno==0 }
                guard let name=Self.exactEntryName(entry) else{return false}
                if name=="." || name==".." { continue }
                guard budget>0 else { return false };budget-=1
                var info=stat()
                guard fstatat(directory,name,&info,AT_SYMLINK_NOFOLLOW)==0, info.st_dev==device else { return false }
                if info.st_mode & S_IFMT == S_IFDIR {
                    let child=openat(directory,name,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child>=0 else { return false }
                    var pinned=stat()
                    let match = fstat(child,&pinned)==0 && pinned.st_dev==info.st_dev && pinned.st_ino==info.st_ino
                    let cleared = match && clear(child,depth:depth+1)
                    close(child)
                    var final=stat()
                    guard cleared, fstatat(directory,name,&final,AT_SYMLINK_NOFOLLOW)==0,
                          final.st_dev==info.st_dev, final.st_ino==info.st_ino,
                          unlinkat(directory,name,AT_REMOVEDIR)==0 else { return false }
                } else {
                    // A link is unlinked itself, never followed.
                    guard unlinkat(directory,name,0)==0 else { return false }
                }
            }
        }
        guard clear(fd,depth:0),stillReachable() else { return false }
        return unlinkat(baseFD,name,AT_REMOVEDIR)==0
    }
}
