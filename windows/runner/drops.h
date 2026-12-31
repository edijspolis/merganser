#ifndef RUNNER_DROPS_H_
#define RUNNER_DROPS_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

// Tells the app what is dragged over its window and dropped on it.
void TakeDrops(HWND view, flutter::BinaryMessenger* messenger);

// Ends that. Call it before the window is gone.
void LeaveDrops(HWND view);

#endif  // RUNNER_DROPS_H_
