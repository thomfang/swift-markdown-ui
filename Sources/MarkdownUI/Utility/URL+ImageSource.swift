import Foundation

extension URL {
  static func markdownDestination(_ source: String, relativeTo baseURL: URL? = nil) -> URL? {
    let destination = source.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !destination.isEmpty, let url = URL(string: destination, relativeTo: baseURL) else { return nil }
    let serialized = url.relativeString
    guard destination.utf8.contains(0x25), serialized != destination, serialized.contains("%25") else { return url }

    // Foundation may encode existing escapes while repairing raw Unicode or spaces.
    // Apply the fix to local paths, including local targets inside a sandbox wrapper.
    let target: URL
    if url.scheme?.lowercased() == "sandbox", (url.host ?? "").isEmpty {
      guard let inner = URL(string: String(destination.dropFirst("sandbox:".count))) else { return url }
      target = inner
    } else {
      target = url
    }
    let host = target.host?.lowercased() ?? ""
    guard (target.scheme == nil && host.isEmpty) || (target.isFileURL && (host.isEmpty || host == "localhost")) else {
      return url
    }

    let path = destination.prefix { $0 != "?" && $0 != "#" }
    let suffix = serialized.drop(while: { $0 != "?" && $0 != "#" })
    let allowed = CharacterSet.urlPathAllowed.union(CharacterSet(charactersIn: ":"))
    guard let escaped = String(path).addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
    // Only restore complete escapes. A bare percent still represents a literal percent.
    let encodedPath = escaped.replacingOccurrences(of: "%25(?=[0-9a-fA-F]{2})", with: "%", options: .regularExpression)
    return URL(string: encodedPath + suffix, relativeTo: baseURL)
  }

  /// Markdown image/link 源串到 URL 的鲁棒解析。
  /// - 优先走标准 URL(string:) 解析（http/https/file:// 等带 scheme 的 URL）
  /// - 失败时若是绝对路径（以 "/" 开头），用 URL(fileURLWithPath:) 处理
  ///   兼容含空格、`~`、特殊字符的本地文件路径，例如 LLM 生成的：
  ///   /var/mobile/Library/Mobile Documents/.../generated-images/foo.png
  /// - 仍失败时尝试百分号编码后再解析
  static func markdownImageURL(source: String, relativeTo baseURL: URL?) -> URL? {
    let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !source.isEmpty else { return nil }
    // 1. 含 scheme 的 URL：http/https/file:// 等，原样返回
    if let url = URL(string: source, relativeTo: baseURL), url.scheme != nil {
      return url
    }
    // 2. 绝对路径：source 可能已被 SiderMarkdown 预处理成 `/var/.../Mobile%20Documents/...`
    //    需要 removingPercentEncoding 还原为真实文件路径再构造 file URL
    if source.hasPrefix("/") {
      let decoded = source.removingPercentEncoding ?? source
      return URL(fileURLWithPath: decoded)
    }
    // 3. 兜底：百分号编码后再尝试解析
    if let encoded = source.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
       let url = URL(string: encoded, relativeTo: baseURL) {
      return url
    }
    return nil
  }
}
