import Foundation
import FindFastCore

let status = FFRunner.run(args: Array(CommandLine.arguments.dropFirst())) { line in
    if line.hasSuffix("\u{0}") {
        FileHandle.standardOutput.write(Data(line.utf8))
    } else {
        print(line)
    }
}
exit(status)
