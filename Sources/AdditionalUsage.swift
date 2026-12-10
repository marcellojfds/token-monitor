import Foundation
import SQLite3

protocol LocalUsageRecord: Decodable {
    func sample(parseDate: (String) -> Date?) -> Sample?
}

private func measuredTokens(input: Int64, cached: Int64, output: Int64,
                            reportedTotal: Int64? = nil) -> Tokens? {
    guard input >= 0, cached >= 0, output >= 0 else { return nil }
    let (sum, overflow) = input.addingReportingOverflow(output)
    guard !overflow else { return nil }
    let total = max(reportedTotal ?? 0, sum)
    guard total > 0 else { return nil }
    return Tokens(input: input, cached: min(input, cached), output: output, total: total)
}

struct GrokUsageRecord: LocalUsageRecord {
    struct Parameters: Decodable {
        struct Update: Decodable {
            struct Usage: Decodable {
                let inputTokens: Int64
                let outputTokens: Int64
                let cachedReadTokens: Int64?
                let totalTokens: Int64?
            }

            let sessionUpdate: String
            let prompt_id: String?
            let usage: Usage?
        }

        let update: Update
    }

    let timestamp: Double
    let method: String
    let params: Parameters

    func sample(parseDate: (String) -> Date?) -> Sample? {
        let update = params.update
        // Streaming counters describe context occupancy, which can shrink after compaction.
        guard method == "_x.ai/session/update", update.sessionUpdate == "turn_completed",
              let id = update.prompt_id, !id.isEmpty, timestamp.isFinite, timestamp > 0,
              let usage = update.usage,
              let tokens = measuredTokens(input: usage.inputTokens, cached: usage.cachedReadTokens ?? 0,
                                          output: usage.outputTokens, reportedTotal: usage.totalTokens) else {
            return nil
        }
        return Sample(key: id, date: Date(timeIntervalSince1970: timestamp), tokens: tokens)
    }
}

struct QwenUsageRecord: LocalUsageRecord {
    struct Usage: Decodable {
        let promptTokenCount: Int64?
        let cachedContentTokenCount: Int64?
        let candidatesTokenCount: Int64?
        let thoughtsTokenCount: Int64?
        let totalTokenCount: Int64?
    }

    let uuid: String
    let timestamp: String
    let type: String
    let usageMetadata: Usage?

    func sample(parseDate: (String) -> Date?) -> Sample? {
        guard type == "assistant", !uuid.isEmpty, let usage = usageMetadata,
              let date = parseDate(timestamp) else { return nil }
        let output = usage.candidatesTokenCount ?? 0
        let thoughts = usage.thoughtsTokenCount ?? 0
        // Some Qwen backends already account for reasoning in the reported total.
        let (inferredOutput, overflow) = output.addingReportingOverflow(thoughts)
        guard output >= 0, thoughts >= 0, !overflow else { return nil }
        guard let tokens = measuredTokens(input: usage.promptTokenCount ?? 0,
                                          cached: usage.cachedContentTokenCount ?? 0,
                                          output: usage.totalTokenCount == nil ? inferredOutput : output,
                                          reportedTotal: usage.totalTokenCount) else { return nil }
        return Sample(key: uuid, date: date, tokens: tokens)
    }
}

private let openCodeCurrentQuery = """
    SELECT m.time_created, json_extract(m.data, '$.tokens.input'), json_extract(m.data, '$.tokens.output'),
           json_extract(m.data, '$.tokens.reasoning'), json_extract(m.data, '$.tokens.cache.read'),
           json_extract(m.data, '$.tokens.cache.write')
    FROM session_message AS m JOIN session AS s ON s.id = m.session_id
    WHERE m.time_created BETWEEN ?1 AND ?2 AND m.type = 'assistant'
      AND (s.fork_session_id IS NULL OR m.time_created >= s.time_created)
      AND json_type(m.data, '$.tokens') = 'object'
    """

private let openCodeLegacyQuery = """
    SELECT time_created, json_extract(data, '$.tokens.input'), json_extract(data, '$.tokens.output'),
           json_extract(data, '$.tokens.reasoning'), json_extract(data, '$.tokens.cache.read'),
           json_extract(data, '$.tokens.cache.write')
    FROM message
    WHERE time_created BETWEEN ?1 AND ?2 AND json_extract(data, '$.role') = 'assistant'
      AND json_type(data, '$.tokens') = 'object'
    """

func readOpenCodeUsage(_ file: URL, startingAt start: Date, endingAt end: Date,
                       visit: (Date, Tokens) -> Void) throws {
    var database: OpaquePointer?
    let openStatus = sqlite3_open_v2(file.path, &database, SQLITE_OPEN_READONLY, nil)
    defer { sqlite3_close(database) }
    guard openStatus == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
    sqlite3_busy_timeout(database, 200)

    var statement: OpaquePointer?
    if sqlite3_prepare_v2(database, openCodeCurrentQuery, -1, &statement, nil) != SQLITE_OK {
        sqlite3_finalize(statement)
        statement = nil
        guard sqlite3_prepare_v2(database, openCodeLegacyQuery, -1, &statement, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
    defer { sqlite3_finalize(statement) }
    sqlite3_bind_int64(statement, 1, Int64((start.timeIntervalSince1970 * 1000).rounded(.up)))
    sqlite3_bind_int64(statement, 2, Int64((end.timeIntervalSince1970 * 1000).rounded(.down)))

    while true {
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return }
        guard status == SQLITE_ROW else { throw CocoaError(.fileReadCorruptFile) }
        let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0)) / 1000)
        let input = sqlite3_column_int64(statement, 1)
        let output = sqlite3_column_int64(statement, 2)
        let reasoning = sqlite3_column_int64(statement, 3)
        let cacheRead = sqlite3_column_int64(statement, 4)
        let cacheWrite = sqlite3_column_int64(statement, 5)
        guard input >= 0, output >= 0, reasoning >= 0, cacheRead >= 0, cacheWrite >= 0 else { continue }
        let (cache, cacheOverflow) = cacheRead.addingReportingOverflow(cacheWrite)
        let (allInput, inputOverflow) = input.addingReportingOverflow(cache)
        let (allOutput, outputOverflow) = output.addingReportingOverflow(reasoning)
        guard !cacheOverflow, !inputOverflow, !outputOverflow,
              let tokens = measuredTokens(input: allInput, cached: cache, output: allOutput) else { continue }
        visit(date, tokens)
    }
}
