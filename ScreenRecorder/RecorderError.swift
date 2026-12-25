import Foundation

enum RecorderError: LocalizedError {
    case noSource
    case folderUnavailable
    case folderNotWritable
    case lowDiskSpace
    case cannotWrite(String)
    case nothingRecorded
    case notAVideo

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
        }
    }
}
