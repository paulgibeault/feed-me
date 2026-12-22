import Foundation

/// A download held in memory (a feed, a page, a picture, artwork) has a size limit, and it's kept while the answer
/// arrives, not afterwards. Any address can answer with something huge (a 500 MB video where a picture should be): a
/// plain `data(for:)` holds all of it before its size can be checked, and iOS ends an app (or an extension, which has
/// far less memory) that uses too much. Compiled into the app and both extensions (this folder).
struct ResponseTooLarge: LocalizedError {
    var errorDescription: String? { "Response too large" }
}

extension URLSession {
    /// The body and the response, refusing (`ResponseTooLarge`) an answer that says it's larger than `max` bytes before
    /// reading any of it, and stopping one that turns out larger as it arrives. `check` sees the response before the
    /// body is read and throws to refuse it (an error status, not a picture, …). A refused answer's task is cancelled.
    /// `truncate`: instead of refusing a larger answer, keep its first `max` bytes (the start of a big web page, whose
    /// `<head>` is all the share extension reads) and cancel the rest.
    func limitedData(for request: URLRequest, max: Int, truncate: Bool = false, delegate: (any URLSessionTaskDelegate)? = nil,
                     check: (URLResponse) throws -> Void = { _ in }) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await self.bytes(for: request, delegate: delegate)
        do {
            if !truncate && response.expectedContentLength > Int64(max) { throw ResponseTooLarge() }
            try check(response)
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(min(response.expectedContentLength, Int64(max)))) }
            // bytes arrive one at a time from a buffer: gather them, so appending to `data` isn't per byte
            let step = 64 * 1024
            var chunk = [UInt8]()
            chunk.reserveCapacity(step)
            for try await b in bytes {
                chunk.append(b)
                if chunk.count == step {
                    guard data.count + chunk.count <= max else {
                        guard truncate else { throw ResponseTooLarge() }
                        data.append(contentsOf: chunk.prefix(max - data.count))
                        bytes.task.cancel()
                        return (data, response)
                    }
                    data.append(contentsOf: chunk)
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            guard data.count + chunk.count <= max else {
                guard truncate else { throw ResponseTooLarge() }
                data.append(contentsOf: chunk.prefix(max - data.count))
                return (data, response)
            }
            data.append(contentsOf: chunk)
            return (data, response)
        } catch {
            bytes.task.cancel()
            throw error
        }
    }
}
