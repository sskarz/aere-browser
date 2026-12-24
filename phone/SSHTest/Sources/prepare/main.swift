// Prepares the "Mac": its identity, a setup link and authorized_keys, as RemoteSetupHost does. Prints authorized_keys.
import AereAgentKit
import Foundation
let dir = "/tmp/aere-ssh-test", helper = "/opt/Aere Browser.app/Contents/Helpers/aere"
let id = RemoteIdentity(); try! id.secret.write(to: URL(fileURLWithPath: dir + "/state/identity"))
let host = RemoteSSHKey.cleanedPublicLine(try! String(contentsOfFile: dir + "/hostkey.pub", encoding: .utf8).trimmingCharacters(in: .newlines))!
let key = RemoteSSHKey(), old = RemoteSSHKey()
try! old.secret.write(to: URL(fileURLWithPath: dir + "/expired"))
let link = RemoteSetupLink(name: "Mac mini", host: id.id, user: "aerehost", addresses: ["10.255.255.1", "127.0.0.2", "127.0.0.1"], hostKey: host, secret: key.secret, expires: Date().addingTimeInterval(600))
try! link.text.write(toFile: dir + "/link", atomically: true, encoding: .utf8)
var text = "# mine\n"
text = RemoteAuthorizedKeys.adding(RemoteAuthorizedKeys.line(key: key.publicLine, helperPath: helper, expires: Date().addingTimeInterval(600))!, to: text)
// Marked as a device's, so that removing the setup link's key doesn't take it.
text = RemoteAuthorizedKeys.adding(RemoteAuthorizedKeys.line(key: old.publicLine, helperPath: helper, device: "old", expires: Date().addingTimeInterval(-600))!, to: text)
print(text, terminator: "")
