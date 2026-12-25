import Foundation

// AI 助记接口异常类型 自定义错误枚举，遵循 LocalizedError 协议，这样可以给出中文错误描述
enum MnemonicServiceError: LocalizedError {
  case invalidURL  // 错误1：URL 拼不出来（地址无效）
  case httpError(Int, String?)  // 错误2：HTTP 状态码不是 2xx。附带状态码，和一条可能为空的错误信息
  case serverError(String)  // 错误3：服务端在 SSE 流里主动推送了 error 事件，附带错误信息
  // LocalizedError 协议要求的属性，返回给用户看的错误文字
  var errorDescription: String? {
    switch self {
    // 根据实例对象分辨哪种错误进行何种处理
    case .invalidURL:
      // 无效 URL
      return "无效的请求地址"
    case .httpError(let code, let message):
      // HTTP 错误
      if let message, !message.isEmpty {
        return message
      }
      return "服务器异常 (\(code))"
    case .serverError(let message):
      // SSE服务端错误
      return message
    }
  }
}

// 后端 SSE 事件负载结构：{"event":"delta|error|done","data":"..."}
private struct MnemonicSSEEvent: Decodable {
  // Decodable：swift内置协议 表示可以从外部格式如JSON解码
  let event: String
  let data: String?
}

// 后端标准错误响应结构（非 200 时尝试提取 head.message）
private struct MnemonicErrorEnvelope: Decodable {
  struct Head: Decodable {
    let message: String?
  }
  let head: Head?
  let message: String?
}

// 原生 AI 助记流式请求服务（直连 Go 后端 SSE 接口）
enum MnemonicService {
  private static let host = "127.0.0.1"
  private static let port = 8080

  // 流式获取 AI 助记内容（支持缓存读取与强制重新生成）
  static func stream(word: String, force: Bool = false) -> AsyncThrowingStream<String, Error> {
    // AsyncThrowingStream：异步的流 能边产数据边向调用方推送 过程中可能会出错
    AsyncThrowingStream { continuation in
      // AsyncThrowingStream { continuation in ... }：创建流
      // continuation：控制器
      // continuation.yield(data)：往流里推数据
      // continuation.finish()：正常结束流
      // continuation.finish(throwing:)：以错误结束流
      let task = Task {
        do {
          let cleanWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !cleanWord.isEmpty else {
            continuation.finish()
            return
          }
          var allowed = CharacterSet.urlPathAllowed
          // 把 / 从“允许不编码的字符白名单”里踢出去，迫使斜杠变成 %2F，从而防止它把 URL 路径拆成多段
          allowed.remove(charactersIn: "/")
          // addingPercentEncoding：对单词做百分号编码（例如空格变成 %20，中文变成 %E4%BD%A0...）
          guard let encodedWord = cleanWord.addingPercentEncoding(withAllowedCharacters: allowed)
          else {
            throw MnemonicServiceError.invalidURL
          }
          // URLComponents：URL 构建器
          var components = URLComponents()
          components.scheme = "http"
          components.host = host
          components.port = port
          // percentEncodedPath：读/写已经完成百分号编码的路径字符串
          components.percentEncodedPath = "/api/word/\(encodedWord)/mnemonic/stream"
          components.queryItems = [
            URLQueryItem(name: "force", value: force ? "true" : "false")
          ]
          // 生成URL对象
          guard let url = components.url else {
            throw MnemonicServiceError.invalidURL
          }
          // 创建HTTP请求
          // URLRequest：承载请求元数据 如超时、请求头、HTTP方法等
          var request = URLRequest(url: url)
          request.timeoutInterval = 60
          // 设置请求头
          request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
          // URLSession：建立连接、发送并接收响应 .shared：全局单例，内置各种默认配置，开箱即用
          // .bytes(for:)：返回逐字节可异步读取的流 第一个参数是流 第二个参数是响应头
          let (bytes, response) = try await URLSession.shared.bytes(for: request)
          // response是URLResponse类型 需要转换成HTTP响应，才能拿状态码
          if let httpResponse = response as? HTTPURLResponse,
            !(200...299).contains(httpResponse.statusCode)
          {
            // 能转成HTTP 且状态码在200～299闭区间
            // Data()：空的二进制缓冲区
            var errorData = Data()
            for try await byte in bytes {
              // 一个字节一个字节的追加到缓冲区
              errorData.append(byte)
              // 最多读 4KB，防止响应体太大
              if errorData.count >= 4096 { break }
            }
            // 响应体解析
            // try?：失败就得到 nil，不抛错
            let envelope = try? JSONDecoder().decode(MnemonicErrorEnvelope.self, from: errorData)
            let msg = envelope?.head?.message ?? envelope?.message
            throw MnemonicServiceError.httpError(httpResponse.statusCode, msg)
          }
          // 状态码正常
          // bytes.lines：解析到换行符字节会分成行 每收到一行执行一次循环
          for try await line in bytes.lines {
            // 检查任务是否被取消
            try Task.checkCancellation()
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }

            let jsonStr = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard !jsonStr.isEmpty, let jsonData = jsonStr.data(using: .utf8) else { continue }

            guard let sseEvent = try? JSONDecoder().decode(MnemonicSSEEvent.self, from: jsonData)
            else {
              continue
            }

            let payload = sseEvent.data ?? ""
            switch sseEvent.event {
            case "delta":
              if !payload.isEmpty {
                continuation.yield(payload)
              }
            case "error":
              throw MnemonicServiceError.serverError(
                payload.isEmpty ? "AI 助记生成异常" : payload
              )
            case "done":
              continuation.finish()
              return
            default:
              break
            }
          }

          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      // 注册回调 流结束时触发 避免调用方不需要了还在后台继续下载
      continuation.onTermination = { _ in
        task.cancel()
      }
    }
  }
}
