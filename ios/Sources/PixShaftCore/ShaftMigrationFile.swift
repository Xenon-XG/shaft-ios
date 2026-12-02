import Foundation

public struct ShaftMigrationFile: Sendable {
  public let backup: ShaftBackup?
  public let accounts: [ShaftAccountImport.Account]
  public let loginProfile: PixivLoginProfile?

  public static func read(from file: URL) throws -> Self {
    try read(ShaftBackup.fileContents(at: file, maximumBytes: GzipBackup.maximumSize))
  }

  public static func read(_ source: Data, allowingToken: Bool = false) throws -> Self {
    guard source.count <= GzipBackup.maximumSize else { throw ShaftBackupError.tooLarge }
    let data = source.starts(with: [0x1f, 0x8b]) ? try GzipBackup.decode(source) : source
    let backup: ShaftBackup?
    do {
      backup = try ShaftBackup.read(data)
    } catch ShaftBackupError.unsupportedVersion {
      throw ShaftBackupError.unsupportedVersion
    } catch {
      backup = nil
    }
    let accounts: [ShaftAccountImport.Account]
    do {
      accounts = try ShaftAccountImport.read(data, allowingToken: allowingToken)
    } catch ShaftAccountImportError.shaftServiceToken where backup == nil {
      throw ShaftAccountImportError.shaftServiceToken
    } catch {
      accounts = []
    }
    let profile = try? PixivLoginProfile.importing(data)
    guard backup != nil || !accounts.isEmpty || profile != nil else {
      throw ShaftBackupError.invalidBackup
    }
    return Self(backup: backup, accounts: accounts, loginProfile: profile)
  }
}
