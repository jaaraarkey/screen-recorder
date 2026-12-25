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
    case missingSound(String)
    case missingLayer(String)
    case notALayer(String)
    case cannotDraw
    case noSpaceToExport(Int64)
    case exportOverSource
    case damagedVideo
    case cannotExport(String)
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
        case .missingSound(let name):
            return "The audio file of the track \"\(name)\" was not found. Connect its drive and reopen the recording, or delete the track."
        case .missingLayer(let name):
            return "The file of the layer \"\(name)\" was not found. Connect its drive and reopen the recording, or delete the layer."
        case .notALayer(let name):
            return "\"\(name)\" could not be opened as a picture or video."
        case .cannotDraw:
            return "A layer could not be drawn over the video."
        case .noSpaceToExport(let bytes):
            return "The video may need up to \(bytes.formatted(.byteCount(style: .file))) of free space. Free up space or choose another folder."
        case .damagedVideo:
            return "This video could not be opened. The file may be damaged or incomplete."
        case .exportOverSource:
            return "This file is used in the project. Choose another name, so the original stays safe."
        case .cannotExport(let reason):
            return "Something went wrong during the export: \(reason)"
        case .microphoneDenied:
            return "Turn on ScreenRecorder in System Settings > Privacy & Security > Microphone, then try again."
        case .noSound(let name):
            return "\(name) has no sound that can be used."
        }
    }
}
