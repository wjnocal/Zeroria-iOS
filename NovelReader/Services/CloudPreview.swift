#if DEBUG
import Foundation

/// In-memory transport used by UI tests. No URLSession or password lookup.
actor CloudPreview {
    private var objects = [String:Data]()
    nonisolated var remote: CloudDAV {
        CloudDAV(base:URL(string:"https://preview.invalid/")!) { method,path,body,headers,_ in
            try await self.send(method,path,body,headers)
        }
    }
    private func send(_ method:String,_ path:String,_ body:Data?,_ headers:[String:String]) throws -> (Int,Data) {
        switch method {
        case "PROPFIND":
            let names = objects.keys.filter { $0.hasPrefix(path) }
            let rows = names.map { "<d:response><d:href>/\($0)</d:href></d:response>" }.joined()
            return (207,Data(("<d:multistatus xmlns:d=\"DAV:\">"+rows+"</d:multistatus>").utf8))
        case "MKCOL": return (201,Data())
        case "PUT":
            guard headers["If-None-Match"] == "*", let body else { throw CloudError.unsafe }
            if objects[path] != nil { return (412,Data()) }
            objects[path] = body
            return (201,Data())
        case "GET": return objects[path].map { (200,$0) } ?? (404,Data())
        default: throw CloudError.unsafe
        }
    }
}

extension LibraryStore {
    func prepareCloudPreview() {
        guard ProcessInfo.processInfo.readerIsTesting else { return }
        let chapter = Chapter(title:"沿江行",content:"清晨，渡口的雾散了。")
        if archive.books.isEmpty {
            archive.books = [BookRecord(title:"山河纪行",author:"林舟",fileType:.txt,chapters:[chapter])]
        }
        archive.webDAV = WebDAVConfiguration(serverURL:"https://preview.invalid/",username:"测试设备",protocolVersion:0,scopedCredential:true)
        cloud.testWiFi = true
        cloud.testRemote = CloudPreview().remote
        cloud.attach(self)
    }
}
#endif
