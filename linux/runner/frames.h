#ifndef RUNNER_FRAMES_H_
#define RUNNER_FRAMES_H_

// Makes every frame cheaper to show on X11. Call it once, before there is a
// window.
void frames_are_opaque();

#endif  // RUNNER_FRAMES_H_
