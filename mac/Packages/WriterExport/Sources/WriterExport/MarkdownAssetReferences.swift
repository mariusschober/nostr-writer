import cmark_gfm
import Foundation
import WriterFoundation

/// Actual Markdown image destinations only. Code examples, ordinary links and
/// remote URLs are not file-operation authority.
public enum MarkdownAssetReferences {
    public static func relativeImagePaths(in source: SourceSnapshot) throws -> Set<String> {
        guard let root = CommonMark.parse(source.string, isExport: false), let steps = cmark_iter_new(root) else { return [] }
        defer { cmark_iter_free(steps); cmark_node_free(root) }
        var result: Set<String> = [], visited = 0
        // Step by step instead of level by level: a file can nest deeper than a stack is high.
        while true {
            let event = cmark_iter_next(steps)
            if event == CMARK_EVENT_DONE { return result }
            guard visited < 400_000 else { throw ContractError.unsupported("The image-reference scan exceeded its bound.") }
            visited += 1
            guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(steps), cmark_node_get_type(node) == CMARK_NODE_IMAGE,
                  let address = cmark_node_get_url(node), let path = String(cString: address).removingPercentEncoding, !path.isEmpty,
                  !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
                  URLComponents(string: path)?.scheme == nil,
                  !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { continue }
            result.insert(path)
        }
    }
}
