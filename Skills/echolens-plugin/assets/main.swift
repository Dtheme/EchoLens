import Foundation

struct Request: Decodable {
    let version: Int
    let command: String
    let query: String
    let language: String
    let settings: [String: String]?
}

struct Item: Encodable {
    let text: String
    let subtitle: String
}

struct Response: Encodable {
    let version = 1
    var items: [Item] = []
    var message: String?
}

func preview(_ request: Request) -> Response {
    let input = request.query
    let zh = request.language.hasPrefix("zh")
    guard request.version == 1, request.command == "__KEYWORD__",
          !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          input.unicodeScalars.count <= 8_000 else {
        return Response(message: zh ? "请输入文本" : "Enter text")
    }
    var items = [Item(text: String(input.unicodeScalars.count), subtitle: zh ? "码点" : "Code points")]
    if request.settings?["includeBytes"] != "false" {
        items.append(Item(text: String(input.utf8.count), subtitle: zh ? "UTF-8 字节" : "UTF-8 bytes"))
    }
    return Response(items: items)
}

let data = FileHandle.standardInput.readDataToEndOfFile()
let request = try JSONDecoder().decode(Request.self, from: data)
FileHandle.standardOutput.write(try JSONEncoder().encode(preview(request)))
