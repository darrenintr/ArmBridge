#include <AudioToolbox/AudioToolbox.h>
#include <stdio.h>

int main(void)
{
    const AudioComponentDescription hal = {
        .componentType = kAudioUnitType_Output,
        .componentSubType = kAudioUnitSubType_HALOutput,
        .componentManufacturer = kAudioUnitManufacturer_Apple,
    };
    AudioComponent component = AudioComponentFindNext(NULL, &hal);
    if (!component) {
        fputs("FAIL: AudioComponentFindNext did not find Apple HAL Output\n", stderr);
        return 1;
    }

    /* Probe the component factory without initializing the unit or enabling I/O. */
    AudioComponentInstance unit = NULL;
    OSStatus status = AudioComponentInstanceNew(component, &unit);
    if (status || !unit) {
        fprintf(stderr, "FAIL: AudioComponentInstanceNew returned %d (instance %s)\n",
                (int)status, unit ? "non-null" : "null");
        return 1;
    }
    status = AudioComponentInstanceDispose(unit);
    if (status) {
        fprintf(stderr, "FAIL: AudioComponentInstanceDispose returned %d\n", (int)status);
        return 1;
    }
    puts("PASS: created and disposed Apple HAL Output");
    return 0;
}
