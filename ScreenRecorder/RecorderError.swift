import Foundation

enum RecorderError: LocalizedError {
    case noSource
    case folderUnavailable
    case folderNotWritable
    case lowDiskSpace
    case cannotWrite(String)
    case nothingRecorded
    case notAVideo
    case noMicrophone
    case cannotPlay
    case microphoneDenied
    case noSound(String)

    var errorDescription: String? {
        switch self {
        case .noSource:
            return "Choose a screen or window first."
        case .folderUnavailable:
            return "The save folder is not available. Connect the drive or choose another folder."
        case .folderNotWritable:
            return "This folder is read-only. The drive may use a format macOS cannot write to, such as NTFS."
        case .lowDiskSpace:
            return "Less than 2 GB is free on this drive. Free up space or choose another folder."
        case .cannotWrite(let reason):
            return "The video could not be written: \(reason)"
        case .nothingRecorded:
            return "No picture was captured, so nothing was saved."
        case .notAVideo:
            return "This file has no video in it, so it cannot be edited."
        case .noMicrophone:
            return "No sound is coming from the microphone. Check that it is connected or choose another one."
        case .cannotPlay:
            return "The video could not be played, so the voice was not recorded."
        case .microphoneDenied:
            return "Turn on ScreenRecorder in System Settings > Privacy & Security > Microphone, then try again."
        case .noSound(let name):
            return "\(name) has no sound that can be used."
        }
    }
}
