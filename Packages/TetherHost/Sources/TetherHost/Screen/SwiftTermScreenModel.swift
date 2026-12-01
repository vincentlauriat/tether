import SwiftTerm

/// Headless screen model of a host session, backed by SwiftTerm.
/// This is the only host file allowed to import SwiftTerm (AD-15).
public final class SwiftTermScreenModel {
    /// Columns of a freshly created screen.
    public static let defaultColumns = 80

    /// Rows of a freshly created screen.
    public static let defaultRows = 24

    public let columns: Int
    public let rows: Int

    public init(columns: Int = SwiftTermScreenModel.defaultColumns, rows: Int = SwiftTermScreenModel.defaultRows) {
        self.columns = columns
        self.rows = rows
    }

    /// Terminal options handed to the headless SwiftTerm terminal.
    public var terminalOptions: TerminalOptions {
        TerminalOptions(cols: columns, rows: rows)
    }
}
