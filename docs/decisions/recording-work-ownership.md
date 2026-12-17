# Recording jobs own their callbacks

A recording session can outlive a cancelled speech job. Swift [task cancellation is cooperative](https://developer.apple.com/documentation/swift/task/cancel()), so the old recognizer can still call back after the student has left the board, cancelled transcription, or started another job. Before this change, every partial caption queued a separate main-actor task which could repopulate the cleared caption. Similarly, returning from the delay after a microphone permission prompt could clear the next request's preparing flag.

- The main-actor session owns independent tickets for microphone preparation and for recognition/summary work. Starting, cancelling or finishing one operation does not grant an earlier callback permission to clear its replacement. Cancelling a job revokes its ticket before sending task cancellation.
- The speech engines only send a string to a [one-element, newest-first retention buffer](https://developer.apple.com/documentation/swift/asyncstream/continuation/bufferingpolicy/bufferingnewest(_:)). This is for the transient caption only. Captured audio, timestamps, committed transcript cues, summaries and crash recovery retain their original paths.
- Engine selection, speech input, clips and cues use checked [Sendable](https://developer.apple.com/documentation/swift/sendable) declarations at the boundary. The screen, recording session and audio engine are not transferred to the caption producer. This is a targeted migration step, not a project-wide Swift 6 switch or a certification of the AVFoundation internals.

## Verification to perform on a device

1. Cancel microphone preparation, return and start a new recording. A delayed result from the first attempt must neither start capture nor unlock the second request.
2. Start live transcription, stop the recording, and verify the final transcript contains the complete recognized cues, including those whose previews were superseded.
3. Cancel file transcription or summarization and immediately start another job. No old caption, error or progress should appear; reopening the board should preserve the intended pending-transcription behavior.
