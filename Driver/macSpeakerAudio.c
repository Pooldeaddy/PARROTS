//
//  macSpeakerAudio.c
//  A minimal userspace CoreAudio HAL driver (AudioServerPlugIn) that presents a
//  virtual loopback device named "macSpeaker Audio". Audio written to its output
//  is copied into a ring buffer and read back on its input, so our app can
//  capture the system's audio, apply an EQ, and forward it to a real device.
//
//  Structure follows Apple's public "NullAudio" sample, extended with a
//  loopback ring buffer (the same technique BlackHole uses).
//

#include <CoreAudio/AudioServerPlugIn.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdint.h>
#include <string.h>
#include <stdio.h>
#include <math.h>

#pragma mark - Configuration

#define kObjectID_PlugIn         1
#define kObjectID_Box            2
#define kObjectID_Device         3
#define kObjectID_Stream_Input   4
#define kObjectID_Stream_Output  5
// Exposing real volume/mute controls is what keeps the F11/F12 keys, the menu
// bar slider and the volume HUD working while this device is the system output.
#define kObjectID_Volume_Output  6
#define kObjectID_Mute_Output    7

#define kVolume_MinDB           -96.0f
#define kVolume_MaxDB             0.0f

#define kDevice_Name             "macSpeaker Audio"
#define kDevice_UID              "macSpeakerAudio:0"
#define kDevice_ModelUID         "macSpeakerAudio:Model"
#define kBox_UID                 "macSpeakerAudio:Box"
#define kManufacturer_Name       "Pooldeaddy"

#define kChannelsPerFrame        2
#define kBitsPerChannel          32
#define kBytesPerFrame           (kChannelsPerFrame * sizeof(Float32))
#define kRingBufferFrames        65536   // must be a power of two

#pragma mark - State

static pthread_mutex_t         gPlugIn_StateMutex = PTHREAD_MUTEX_INITIALIZER;
static UInt32                  gPlugIn_RefCount   = 0;
static AudioServerPlugInHostRef gPlugIn_Host      = NULL;

static Boolean                 gBox_Acquired      = true;
static CFStringRef             gBox_Name          = NULL;

static Float64                 gDevice_SampleRate      = 48000.0;
static UInt64                  gDevice_IOIsRunning      = 0;
static Float64                 gDevice_HostTicksPerFrame = 0.0;
static UInt64                  gDevice_NumberTimeStamps  = 0;
static Float64                 gDevice_AnchorSampleTime  = 0.0;
static UInt64                  gDevice_AnchorHostTime    = 0;

static Boolean                 gStream_Input_IsActive  = true;
static Boolean                 gStream_Output_IsActive = true;

// Output volume as a 0…1 scalar, plus mute. Applied to the audio on its way
// into the ring buffer so the level the user sets is what the EQ engine (and
// therefore the real device) receives.
static Float32                 gVolume_Scalar = 1.0f;
static Boolean                 gMute          = false;

/// Maps a 0…1 scalar to a gain, matching the curve CoreAudio uses for the
/// system slider (roughly cubic) so the taper feels like every other device.
static Float32 macSpeaker_ScalarToGain(Float32 inScalar) {
    if (inScalar <= 0.0f) return 0.0f;
    if (inScalar >= 1.0f) return 1.0f;
    return inScalar * inScalar * inScalar;
}

static Float32 macSpeaker_ScalarToDB(Float32 inScalar) {
    Float32 gain = macSpeaker_ScalarToGain(inScalar);
    if (gain <= 0.0f) return kVolume_MinDB;
    Float32 db = 20.0f * log10f(gain);
    if (db < kVolume_MinDB) db = kVolume_MinDB;
    if (db > kVolume_MaxDB) db = kVolume_MaxDB;
    return db;
}

static Float32 macSpeaker_DBToScalar(Float32 inDB) {
    if (inDB <= kVolume_MinDB) return 0.0f;
    if (inDB >= kVolume_MaxDB) return 1.0f;
    Float32 gain = powf(10.0f, inDB / 20.0f);
    return cbrtf(gain);
}

// The loopback ring buffer: interleaved stereo Float32.
static Float32                 gRingBuffer[kRingBufferFrames * kChannelsPerFrame];

#pragma mark - Prototypes

static void*     macSpeaker_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID);
static HRESULT   macSpeaker_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface);
static ULONG     macSpeaker_AddRef(void* inDriver);
static ULONG     macSpeaker_Release(void* inDriver);
static OSStatus  macSpeaker_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus  macSpeaker_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription, const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID);
static OSStatus  macSpeaker_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID);
static OSStatus  macSpeaker_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus  macSpeaker_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus  macSpeaker_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo);
static OSStatus  macSpeaker_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo);
static Boolean   macSpeaker_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress);
static OSStatus  macSpeaker_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable);
static OSStatus  macSpeaker_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32* outDataSize);
static OSStatus  macSpeaker_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize, void* outData);
static OSStatus  macSpeaker_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, const void* inData);
static OSStatus  macSpeaker_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus  macSpeaker_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus  macSpeaker_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed);
static OSStatus  macSpeaker_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean* outWillDo, Boolean* outWillDoInPlace);
static OSStatus  macSpeaker_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo);
static OSStatus  macSpeaker_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo, void* ioMainBuffer, void* ioSecondaryBuffer);
static OSStatus  macSpeaker_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo);

#pragma mark - Interface dispatch table

static AudioServerPlugInDriverInterface gAudioServerPlugInDriverInterface = {
    NULL,
    macSpeaker_QueryInterface,
    macSpeaker_AddRef,
    macSpeaker_Release,
    macSpeaker_Initialize,
    macSpeaker_CreateDevice,
    macSpeaker_DestroyDevice,
    macSpeaker_AddDeviceClient,
    macSpeaker_RemoveDeviceClient,
    macSpeaker_PerformDeviceConfigurationChange,
    macSpeaker_AbortDeviceConfigurationChange,
    macSpeaker_HasProperty,
    macSpeaker_IsPropertySettable,
    macSpeaker_GetPropertyDataSize,
    macSpeaker_GetPropertyData,
    macSpeaker_SetPropertyData,
    macSpeaker_StartIO,
    macSpeaker_StopIO,
    macSpeaker_GetZeroTimeStamp,
    macSpeaker_WillDoIOOperation,
    macSpeaker_BeginIOOperation,
    macSpeaker_DoIOOperation,
    macSpeaker_EndIOOperation
};
static AudioServerPlugInDriverInterface* gAudioServerPlugInDriverInterfacePtr = &gAudioServerPlugInDriverInterface;
static AudioServerPlugInDriverRef        gAudioServerPlugInDriverRef = &gAudioServerPlugInDriverInterfacePtr;

#pragma mark - Factory

void* macSpeakerCreate(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID);
void* macSpeakerCreate(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    #pragma unused(inAllocator)
    void* theAnswer = NULL;
    if (CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) {
        theAnswer = gAudioServerPlugInDriverRef;
    }
    return theAnswer;
}

#pragma mark - Inheritance / lifecycle

static HRESULT macSpeaker_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    if (inDriver != gAudioServerPlugInDriverRef) return E_NOINTERFACE;
    if (outInterface == NULL) return kAudioHardwareIllegalOperationError;

    CFUUIDRef theRequestedUUID = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (theRequestedUUID == NULL) return E_NOINTERFACE;

    HRESULT theAnswer;
    if (CFEqual(theRequestedUUID, IUnknownUUID) || CFEqual(theRequestedUUID, kAudioServerPlugInDriverInterfaceUUID)) {
        pthread_mutex_lock(&gPlugIn_StateMutex);
        ++gPlugIn_RefCount;
        pthread_mutex_unlock(&gPlugIn_StateMutex);
        *outInterface = gAudioServerPlugInDriverRef;
        theAnswer = S_OK;
    } else {
        theAnswer = E_NOINTERFACE;
    }
    CFRelease(theRequestedUUID);
    return theAnswer;
}

static ULONG macSpeaker_AddRef(void* inDriver) {
    if (inDriver != gAudioServerPlugInDriverRef) return 0;
    pthread_mutex_lock(&gPlugIn_StateMutex);
    if (gPlugIn_RefCount < UINT32_MAX) ++gPlugIn_RefCount;
    ULONG theAnswer = gPlugIn_RefCount;
    pthread_mutex_unlock(&gPlugIn_StateMutex);
    return theAnswer;
}

static ULONG macSpeaker_Release(void* inDriver) {
    if (inDriver != gAudioServerPlugInDriverRef) return 0;
    pthread_mutex_lock(&gPlugIn_StateMutex);
    if (gPlugIn_RefCount > 0) --gPlugIn_RefCount;
    ULONG theAnswer = gPlugIn_RefCount;
    pthread_mutex_unlock(&gPlugIn_StateMutex);
    return theAnswer;
}

static OSStatus macSpeaker_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gAudioServerPlugInDriverRef) return kAudioHardwareBadObjectError;
    gPlugIn_Host = inHost;

    // Compute host ticks per audio frame for the timestamp engine.
    struct mach_timebase_info theTimeBaseInfo;
    mach_timebase_info(&theTimeBaseInfo);
    Float64 theHostClockFrequency = (Float64)theTimeBaseInfo.denom / (Float64)theTimeBaseInfo.numer;
    theHostClockFrequency *= 1000000000.0;
    gDevice_HostTicksPerFrame = theHostClockFrequency / gDevice_SampleRate;

    gBox_Name = CFStringCreateWithCString(NULL, "macSpeaker", kCFStringEncodingUTF8);
    memset(gRingBuffer, 0, sizeof(gRingBuffer));
    return kAudioHardwareNoError;
}

static OSStatus macSpeaker_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription, const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID) {
    #pragma unused(inDriver, inDescription, inClientInfo, outDeviceObjectID)
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus macSpeaker_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    #pragma unused(inDriver, inDeviceObjectID)
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus macSpeaker_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo) {
    #pragma unused(inDriver, inDeviceObjectID, inClientInfo)
    return kAudioHardwareNoError;
}

static OSStatus macSpeaker_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo) {
    #pragma unused(inDriver, inDeviceObjectID, inClientInfo)
    return kAudioHardwareNoError;
}

static OSStatus macSpeaker_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo) {
    #pragma unused(inDriver, inDeviceObjectID, inChangeInfo)
    // The only change actions we advertise are sample-rate changes, encoded as
    // the new rate in inChangeAction.
    if (inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gPlugIn_StateMutex);
    gDevice_SampleRate = (Float64)inChangeAction;
    struct mach_timebase_info theTimeBaseInfo;
    mach_timebase_info(&theTimeBaseInfo);
    Float64 theHostClockFrequency = ((Float64)theTimeBaseInfo.denom / (Float64)theTimeBaseInfo.numer) * 1000000000.0;
    gDevice_HostTicksPerFrame = theHostClockFrequency / gDevice_SampleRate;
    pthread_mutex_unlock(&gPlugIn_StateMutex);
    return kAudioHardwareNoError;
}

static OSStatus macSpeaker_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo) {
    #pragma unused(inDriver, inDeviceObjectID, inChangeAction, inChangeInfo)
    return kAudioHardwareNoError;
}

#pragma mark - IO

static OSStatus macSpeaker_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    #pragma unused(inDriver, inClientID)
    if (inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gPlugIn_StateMutex);
    if (gDevice_IOIsRunning == 0) {
        gDevice_NumberTimeStamps = 0;
        gDevice_AnchorSampleTime = 0;
        gDevice_AnchorHostTime = mach_absolute_time();
        memset(gRingBuffer, 0, sizeof(gRingBuffer));
    }
    ++gDevice_IOIsRunning;
    pthread_mutex_unlock(&gPlugIn_StateMutex);
    return kAudioHardwareNoError;
}

static OSStatus macSpeaker_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    #pragma unused(inDriver, inClientID)
    if (inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gPlugIn_StateMutex);
    if (gDevice_IOIsRunning > 0) --gDevice_IOIsRunning;
    pthread_mutex_unlock(&gPlugIn_StateMutex);
    return kAudioHardwareNoError;
}

static OSStatus macSpeaker_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed) {
    #pragma unused(inDriver, inClientID)
    if (inDeviceObjectID != kObjectID_Device) return kAudioHardwareBadObjectError;

    pthread_mutex_lock(&gPlugIn_StateMutex);
    UInt64 theCurrentHostTime = mach_absolute_time();

    // Re-anchor lazily so a leaked StartIO (e.g. a client that crashed without
    // calling StopIO) can never wedge the timeline.
    if (gDevice_AnchorHostTime == 0 || theCurrentHostTime < gDevice_AnchorHostTime) {
        gDevice_AnchorHostTime = theCurrentHostTime;
    }

    // Derive the current zero timestamp DIRECTLY from elapsed host time rather
    // than incrementing a counter one step per call — this jumps straight to the
    // correct period and self-heals after any stall.
    Float64 theHostTicksPerRingBuffer = gDevice_HostTicksPerFrame * (Float64)kRingBufferFrames;
    UInt64 theElapsed = theCurrentHostTime - gDevice_AnchorHostTime;
    UInt64 thePeriods = (UInt64)((Float64)theElapsed / theHostTicksPerRingBuffer);

    gDevice_NumberTimeStamps = thePeriods;
    *outSampleTime = (Float64)(thePeriods * kRingBufferFrames);
    *outHostTime = gDevice_AnchorHostTime + (UInt64)((Float64)thePeriods * theHostTicksPerRingBuffer);
    *outSeed = 1;
    pthread_mutex_unlock(&gPlugIn_StateMutex);
    return kAudioHardwareNoError;
}

static OSStatus macSpeaker_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean* outWillDo, Boolean* outWillDoInPlace) {
    #pragma unused(inDriver, inDeviceObjectID, inClientID)
    Boolean willDo = false;
    Boolean willDoInPlace = true;
    switch (inOperationID) {
        case kAudioServerPlugInIOOperationReadInput:
        case kAudioServerPlugInIOOperationWriteMix:
            willDo = true;
            willDoInPlace = true;
            break;
    }
    if (outWillDo != NULL) *outWillDo = willDo;
    if (outWillDoInPlace != NULL) *outWillDoInPlace = willDoInPlace;
    return kAudioHardwareNoError;
}

static OSStatus macSpeaker_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    #pragma unused(inDriver, inDeviceObjectID, inClientID, inOperationID, inIOBufferFrameSize, inIOCycleInfo)
    return kAudioHardwareNoError;
}

static OSStatus macSpeaker_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo, void* ioMainBuffer, void* ioSecondaryBuffer) {
    #pragma unused(inDriver, inDeviceObjectID, inStreamObjectID, inClientID, ioSecondaryBuffer)
    if (ioMainBuffer == NULL) return kAudioHardwareNoError;

    const UInt32 channels = kChannelsPerFrame;
    Float32* buffer = (Float32*)ioMainBuffer;

    if (inOperationID == kAudioServerPlugInIOOperationWriteMix) {
        // App -> device: apply the device's own volume/mute, then stash the
        // mixed output into the ring buffer. Doing it here is what makes the
        // volume keys and the system HUD actually affect what the user hears.
        pthread_mutex_lock(&gPlugIn_StateMutex);
        Float32 gain = gMute ? 0.0f : macSpeaker_ScalarToGain(gVolume_Scalar);
        pthread_mutex_unlock(&gPlugIn_StateMutex);

        UInt64 sampleTime = (UInt64)inIOCycleInfo->mOutputTime.mSampleTime;
        for (UInt32 frame = 0; frame < inIOBufferFrameSize; ++frame) {
            UInt64 ringFrame = (sampleTime + frame) % kRingBufferFrames;
            for (UInt32 ch = 0; ch < channels; ++ch) {
                gRingBuffer[ringFrame * channels + ch] = buffer[frame * channels + ch] * gain;
            }
        }
    } else if (inOperationID == kAudioServerPlugInIOOperationReadInput) {
        // Device -> app: hand back what was written, so our capture hears it.
        UInt64 sampleTime = (UInt64)inIOCycleInfo->mInputTime.mSampleTime;
        for (UInt32 frame = 0; frame < inIOBufferFrameSize; ++frame) {
            UInt64 ringFrame = (sampleTime + frame) % kRingBufferFrames;
            for (UInt32 ch = 0; ch < channels; ++ch) {
                buffer[frame * channels + ch] = gRingBuffer[ringFrame * channels + ch];
            }
        }
    }
    return kAudioHardwareNoError;
}

static OSStatus macSpeaker_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    #pragma unused(inDriver, inDeviceObjectID, inClientID, inOperationID, inIOBufferFrameSize, inIOCycleInfo)
    return kAudioHardwareNoError;
}

#pragma mark - Property helpers

static void FillOutASBD(AudioStreamBasicDescription* outASBD) {
    outASBD->mSampleRate       = gDevice_SampleRate;
    outASBD->mFormatID         = kAudioFormatLinearPCM;
    outASBD->mFormatFlags      = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    outASBD->mBytesPerPacket   = kBytesPerFrame;
    outASBD->mFramesPerPacket  = 1;
    outASBD->mBytesPerFrame    = kBytesPerFrame;
    outASBD->mChannelsPerFrame = kChannelsPerFrame;
    outASBD->mBitsPerChannel   = kBitsPerChannel;
    outASBD->mReserved         = 0;
}

#pragma mark - HasProperty

static Boolean macSpeaker_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress) {
    #pragma unused(inDriver, inClientProcessID)
    if (inAddress == NULL) return false;

    switch (inObjectID) {
        case kObjectID_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyManufacturer:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioPlugInPropertyBoxList:
                case kAudioPlugInPropertyTranslateUIDToBox:
                case kAudioPlugInPropertyDeviceList:
                case kAudioPlugInPropertyTranslateUIDToDevice:
                case kAudioPlugInPropertyResourceBundle:
                    return true;
            }
            return false;

        case kObjectID_Box:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyName:
                case kAudioObjectPropertyModelName:
                case kAudioObjectPropertyManufacturer:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioObjectPropertyIdentify:
                case kAudioObjectPropertySerialNumber:
                case kAudioObjectPropertyFirmwareVersion:
                case kAudioBoxPropertyBoxUID:
                case kAudioBoxPropertyTransportType:
                case kAudioBoxPropertyHasAudio:
                case kAudioBoxPropertyHasVideo:
                case kAudioBoxPropertyHasMIDI:
                case kAudioBoxPropertyIsProtected:
                case kAudioBoxPropertyAcquired:
                case kAudioBoxPropertyAcquisitionFailed:
                case kAudioBoxPropertyDeviceList:
                    return true;
            }
            return false;

        case kObjectID_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyName:
                case kAudioObjectPropertyManufacturer:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioDevicePropertyDeviceUID:
                case kAudioDevicePropertyModelUID:
                case kAudioDevicePropertyTransportType:
                case kAudioDevicePropertyRelatedDevices:
                case kAudioDevicePropertyClockDomain:
                case kAudioDevicePropertyDeviceIsAlive:
                case kAudioDevicePropertyDeviceIsRunning:
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
                case kAudioDevicePropertyLatency:
                case kAudioDevicePropertyStreams:
                case kAudioObjectPropertyControlList:
                case kAudioDevicePropertySafetyOffset:
                case kAudioDevicePropertyNominalSampleRate:
                case kAudioDevicePropertyAvailableNominalSampleRates:
                case kAudioDevicePropertyIsHidden:
                case kAudioDevicePropertyZeroTimeStampPeriod:
                case kAudioDevicePropertyPreferredChannelsForStereo:
                case kAudioDevicePropertyPreferredChannelLayout:
                    return true;
            }
            return false;

        case kObjectID_Volume_Output:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioControlPropertyScope:
                case kAudioControlPropertyElement:
                case kAudioLevelControlPropertyScalarValue:
                case kAudioLevelControlPropertyDecibelValue:
                case kAudioLevelControlPropertyDecibelRange:
                case kAudioLevelControlPropertyConvertScalarToDecibels:
                case kAudioLevelControlPropertyConvertDecibelsToScalar:
                    return true;
            }
            return false;

        case kObjectID_Mute_Output:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioControlPropertyScope:
                case kAudioControlPropertyElement:
                case kAudioBooleanControlPropertyValue:
                    return true;
            }
            return false;

        case kObjectID_Stream_Input:
        case kObjectID_Stream_Output:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioStreamPropertyIsActive:
                case kAudioStreamPropertyDirection:
                case kAudioStreamPropertyTerminalType:
                case kAudioStreamPropertyStartingChannel:
                case kAudioStreamPropertyLatency:
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                case kAudioStreamPropertyAvailableVirtualFormats:
                case kAudioStreamPropertyAvailablePhysicalFormats:
                    return true;
            }
            return false;
    }
    return false;
}

#pragma mark - IsPropertySettable

static OSStatus macSpeaker_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable) {
    #pragma unused(inDriver, inClientProcessID)
    if (inAddress == NULL || outIsSettable == NULL) return kAudioHardwareIllegalOperationError;

    Boolean settable = false;
    switch (inObjectID) {
        case kObjectID_Box:
            if (inAddress->mSelector == kAudioObjectPropertyIdentify ||
                inAddress->mSelector == kAudioBoxPropertyAcquired ||
                inAddress->mSelector == kAudioObjectPropertyName) {
                settable = true;
            }
            break;
        case kObjectID_Device:
            if (inAddress->mSelector == kAudioDevicePropertyNominalSampleRate) {
                settable = true;
            }
            break;
        case kObjectID_Volume_Output:
            if (inAddress->mSelector == kAudioLevelControlPropertyScalarValue ||
                inAddress->mSelector == kAudioLevelControlPropertyDecibelValue) {
                settable = true;
            }
            break;
        case kObjectID_Mute_Output:
            if (inAddress->mSelector == kAudioBooleanControlPropertyValue) {
                settable = true;
            }
            break;
        case kObjectID_Stream_Input:
        case kObjectID_Stream_Output:
            if (inAddress->mSelector == kAudioStreamPropertyIsActive ||
                inAddress->mSelector == kAudioStreamPropertyVirtualFormat ||
                inAddress->mSelector == kAudioStreamPropertyPhysicalFormat) {
                settable = true;
            }
            break;
    }
    *outIsSettable = settable;
    return kAudioHardwareNoError;
}

#pragma mark - GetPropertyDataSize

static OSStatus macSpeaker_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32* outDataSize) {
    #pragma unused(inDriver, inClientProcessID, inQualifierDataSize, inQualifierData)
    if (inAddress == NULL || outDataSize == NULL) return kAudioHardwareIllegalOperationError;

    UInt32 size = 0;
    switch (inObjectID) {
        case kObjectID_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:              size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:                  size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:                  size = sizeof(AudioObjectID); break;
                case kAudioObjectPropertyManufacturer:           size = sizeof(CFStringRef); break;
                case kAudioObjectPropertyOwnedObjects:           size = 2 * sizeof(AudioObjectID); break;
                case kAudioPlugInPropertyBoxList:                size = 1 * sizeof(AudioObjectID); break;
                case kAudioPlugInPropertyTranslateUIDToBox:      size = sizeof(AudioObjectID); break;
                case kAudioPlugInPropertyDeviceList:             size = 1 * sizeof(AudioObjectID); break;
                case kAudioPlugInPropertyTranslateUIDToDevice:   size = sizeof(AudioObjectID); break;
                case kAudioPlugInPropertyResourceBundle:         size = sizeof(CFStringRef); break;
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        case kObjectID_Box:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:              size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:                  size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:                  size = sizeof(AudioObjectID); break;
                case kAudioObjectPropertyName:                   size = sizeof(CFStringRef); break;
                case kAudioObjectPropertyModelName:              size = sizeof(CFStringRef); break;
                case kAudioObjectPropertyManufacturer:           size = sizeof(CFStringRef); break;
                case kAudioObjectPropertyOwnedObjects:           size = 0; break;
                case kAudioObjectPropertyIdentify:               size = sizeof(UInt32); break;
                case kAudioObjectPropertySerialNumber:           size = sizeof(CFStringRef); break;
                case kAudioObjectPropertyFirmwareVersion:        size = sizeof(CFStringRef); break;
                case kAudioBoxPropertyBoxUID:                    size = sizeof(CFStringRef); break;
                case kAudioBoxPropertyTransportType:             size = sizeof(UInt32); break;
                case kAudioBoxPropertyHasAudio:                  size = sizeof(UInt32); break;
                case kAudioBoxPropertyHasVideo:                  size = sizeof(UInt32); break;
                case kAudioBoxPropertyHasMIDI:                   size = sizeof(UInt32); break;
                case kAudioBoxPropertyIsProtected:               size = sizeof(UInt32); break;
                case kAudioBoxPropertyAcquired:                  size = sizeof(UInt32); break;
                case kAudioBoxPropertyAcquisitionFailed:         size = sizeof(UInt32); break;
                case kAudioBoxPropertyDeviceList:                size = (gBox_Acquired ? 1 : 0) * sizeof(AudioObjectID); break;
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        case kObjectID_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:              size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:                  size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:                  size = sizeof(AudioObjectID); break;
                case kAudioObjectPropertyName:                   size = sizeof(CFStringRef); break;
                case kAudioObjectPropertyManufacturer:           size = sizeof(CFStringRef); break;
                case kAudioObjectPropertyOwnedObjects:
                    if (inAddress->mScope == kAudioObjectPropertyScopeInput) size = 1 * sizeof(AudioObjectID);
                    else if (inAddress->mScope == kAudioObjectPropertyScopeOutput) size = 3 * sizeof(AudioObjectID);
                    else size = 4 * sizeof(AudioObjectID);
                    break;
                case kAudioDevicePropertyDeviceUID:              size = sizeof(CFStringRef); break;
                case kAudioDevicePropertyModelUID:               size = sizeof(CFStringRef); break;
                case kAudioDevicePropertyTransportType:          size = sizeof(UInt32); break;
                case kAudioDevicePropertyRelatedDevices:         size = 1 * sizeof(AudioObjectID); break;
                case kAudioDevicePropertyClockDomain:            size = sizeof(UInt32); break;
                case kAudioDevicePropertyDeviceIsAlive:          size = sizeof(UInt32); break;
                case kAudioDevicePropertyDeviceIsRunning:        size = sizeof(UInt32); break;
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:        size = sizeof(UInt32); break;
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:  size = sizeof(UInt32); break;
                case kAudioDevicePropertyLatency:               size = sizeof(UInt32); break;
                case kAudioDevicePropertyStreams:
                    if (inAddress->mScope == kAudioObjectPropertyScopeInput ||
                        inAddress->mScope == kAudioObjectPropertyScopeOutput) size = 1 * sizeof(AudioObjectID);
                    else size = 2 * sizeof(AudioObjectID);
                    break;
                case kAudioObjectPropertyControlList:          size = 2 * sizeof(AudioObjectID); break;
                case kAudioDevicePropertySafetyOffset:          size = sizeof(UInt32); break;
                case kAudioDevicePropertyNominalSampleRate:     size = sizeof(Float64); break;
                case kAudioDevicePropertyAvailableNominalSampleRates: size = 2 * sizeof(AudioValueRange); break;
                case kAudioDevicePropertyIsHidden:              size = sizeof(UInt32); break;
                case kAudioDevicePropertyZeroTimeStampPeriod:   size = sizeof(UInt32); break;
                case kAudioDevicePropertyPreferredChannelsForStereo: size = 2 * sizeof(UInt32); break;
                case kAudioDevicePropertyPreferredChannelLayout: size = offsetof(AudioChannelLayout, mChannelDescriptions) + (kChannelsPerFrame * sizeof(AudioChannelDescription)); break;
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        case kObjectID_Volume_Output:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:                       size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:                           size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:                           size = sizeof(AudioObjectID); break;
                case kAudioControlPropertyScope:                          size = sizeof(AudioObjectPropertyScope); break;
                case kAudioControlPropertyElement:                        size = sizeof(AudioObjectPropertyElement); break;
                case kAudioLevelControlPropertyScalarValue:               size = sizeof(Float32); break;
                case kAudioLevelControlPropertyDecibelValue:              size = sizeof(Float32); break;
                case kAudioLevelControlPropertyDecibelRange:              size = sizeof(AudioValueRange); break;
                case kAudioLevelControlPropertyConvertScalarToDecibels:   size = sizeof(Float32); break;
                case kAudioLevelControlPropertyConvertDecibelsToScalar:   size = sizeof(Float32); break;
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        case kObjectID_Mute_Output:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:              size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:                  size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:                  size = sizeof(AudioObjectID); break;
                case kAudioControlPropertyScope:                 size = sizeof(AudioObjectPropertyScope); break;
                case kAudioControlPropertyElement:               size = sizeof(AudioObjectPropertyElement); break;
                case kAudioBooleanControlPropertyValue:          size = sizeof(UInt32); break;
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        case kObjectID_Stream_Input:
        case kObjectID_Stream_Output:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:              size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:                  size = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:                  size = sizeof(AudioObjectID); break;
                case kAudioStreamPropertyIsActive:               size = sizeof(UInt32); break;
                case kAudioStreamPropertyDirection:              size = sizeof(UInt32); break;
                case kAudioStreamPropertyTerminalType:           size = sizeof(UInt32); break;
                case kAudioStreamPropertyStartingChannel:        size = sizeof(UInt32); break;
                case kAudioStreamPropertyLatency:                size = sizeof(UInt32); break;
                case kAudioStreamPropertyVirtualFormat:          size = sizeof(AudioStreamBasicDescription); break;
                case kAudioStreamPropertyPhysicalFormat:         size = sizeof(AudioStreamBasicDescription); break;
                case kAudioStreamPropertyAvailableVirtualFormats:  size = 2 * sizeof(AudioStreamRangedDescription); break;
                case kAudioStreamPropertyAvailablePhysicalFormats: size = 2 * sizeof(AudioStreamRangedDescription); break;
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        default:
            return kAudioHardwareBadObjectError;
    }
    *outDataSize = size;
    return kAudioHardwareNoError;
}

#pragma mark - GetPropertyData

static OSStatus macSpeaker_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    #pragma unused(inDriver, inClientProcessID, inQualifierDataSize, inQualifierData)
    if (inAddress == NULL || outDataSize == NULL || outData == NULL) return kAudioHardwareIllegalOperationError;

    UInt32 written = 0;

    switch (inObjectID) {
        case kObjectID_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    *(AudioClassID*)outData = kAudioObjectClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:
                    *(AudioClassID*)outData = kAudioPlugInClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:
                    *(AudioObjectID*)outData = kAudioObjectUnknown; written = sizeof(AudioObjectID); break;
                case kAudioObjectPropertyManufacturer:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, kManufacturer_Name, kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                case kAudioObjectPropertyOwnedObjects: {
                    AudioObjectID* ids = (AudioObjectID*)outData;
                    UInt32 cap = inDataSize / sizeof(AudioObjectID);
                    if (cap >= 1) { ids[0] = kObjectID_Box; written += sizeof(AudioObjectID); }
                    if (cap >= 2) { ids[1] = kObjectID_Device; written += sizeof(AudioObjectID); }
                    break;
                }
                case kAudioPlugInPropertyBoxList: {
                    AudioObjectID* ids = (AudioObjectID*)outData;
                    if (inDataSize >= sizeof(AudioObjectID)) { ids[0] = kObjectID_Box; written = sizeof(AudioObjectID); }
                    break;
                }
                case kAudioPlugInPropertyTranslateUIDToBox: {
                    CFStringRef uid = (inQualifierData != NULL) ? *(CFStringRef*)inQualifierData : NULL;
                    AudioObjectID result = kAudioObjectUnknown;
                    if (uid != NULL) {
                        CFStringRef mine = CFStringCreateWithCString(NULL, kBox_UID, kCFStringEncodingUTF8);
                        if (CFEqual(uid, mine)) result = kObjectID_Box;
                        CFRelease(mine);
                    }
                    *(AudioObjectID*)outData = result; written = sizeof(AudioObjectID); break;
                }
                case kAudioPlugInPropertyDeviceList: {
                    AudioObjectID* ids = (AudioObjectID*)outData;
                    if (inDataSize >= sizeof(AudioObjectID)) { ids[0] = kObjectID_Device; written = sizeof(AudioObjectID); }
                    break;
                }
                case kAudioPlugInPropertyTranslateUIDToDevice: {
                    CFStringRef uid = (inQualifierData != NULL) ? *(CFStringRef*)inQualifierData : NULL;
                    AudioObjectID result = kAudioObjectUnknown;
                    if (uid != NULL) {
                        CFStringRef mine = CFStringCreateWithCString(NULL, kDevice_UID, kCFStringEncodingUTF8);
                        if (CFEqual(uid, mine)) result = kObjectID_Device;
                        CFRelease(mine);
                    }
                    *(AudioObjectID*)outData = result; written = sizeof(AudioObjectID); break;
                }
                case kAudioPlugInPropertyResourceBundle:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, "", kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        case kObjectID_Box:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:  *(AudioClassID*)outData = kAudioObjectClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:      *(AudioClassID*)outData = kAudioBoxClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:      *(AudioObjectID*)outData = kObjectID_PlugIn; written = sizeof(AudioObjectID); break;
                case kAudioObjectPropertyName:
                    *(CFStringRef*)outData = (gBox_Name != NULL) ? (CFStringRef)CFRetain(gBox_Name) : CFStringCreateWithCString(NULL, "macSpeaker", kCFStringEncodingUTF8);
                    written = sizeof(CFStringRef); break;
                case kAudioObjectPropertyModelName:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, "macSpeaker Virtual Box", kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                case kAudioObjectPropertyManufacturer:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, kManufacturer_Name, kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                case kAudioObjectPropertyOwnedObjects: written = 0; break;
                case kAudioObjectPropertyIdentify:   *(UInt32*)outData = 0; written = sizeof(UInt32); break;
                case kAudioObjectPropertySerialNumber:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, "0001", kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                case kAudioObjectPropertyFirmwareVersion:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, "1.0", kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                case kAudioBoxPropertyBoxUID:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, kBox_UID, kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                case kAudioBoxPropertyTransportType: *(UInt32*)outData = kAudioDeviceTransportTypeVirtual; written = sizeof(UInt32); break;
                case kAudioBoxPropertyHasAudio:      *(UInt32*)outData = 1; written = sizeof(UInt32); break;
                case kAudioBoxPropertyHasVideo:      *(UInt32*)outData = 0; written = sizeof(UInt32); break;
                case kAudioBoxPropertyHasMIDI:       *(UInt32*)outData = 0; written = sizeof(UInt32); break;
                case kAudioBoxPropertyIsProtected:   *(UInt32*)outData = 0; written = sizeof(UInt32); break;
                case kAudioBoxPropertyAcquired:      *(UInt32*)outData = gBox_Acquired ? 1 : 0; written = sizeof(UInt32); break;
                case kAudioBoxPropertyAcquisitionFailed: *(UInt32*)outData = 0; written = sizeof(UInt32); break;
                case kAudioBoxPropertyDeviceList: {
                    AudioObjectID* ids = (AudioObjectID*)outData;
                    if (gBox_Acquired && inDataSize >= sizeof(AudioObjectID)) { ids[0] = kObjectID_Device; written = sizeof(AudioObjectID); }
                    break;
                }
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        case kObjectID_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:  *(AudioClassID*)outData = kAudioObjectClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:      *(AudioClassID*)outData = kAudioDeviceClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:      *(AudioObjectID*)outData = kObjectID_PlugIn; written = sizeof(AudioObjectID); break;
                case kAudioObjectPropertyName:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, kDevice_Name, kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                case kAudioObjectPropertyManufacturer:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, kManufacturer_Name, kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                case kAudioDevicePropertyStreams: {
                    AudioObjectID* ids = (AudioObjectID*)outData;
                    UInt32 cap = inDataSize / sizeof(AudioObjectID);
                    if (inAddress->mScope == kAudioObjectPropertyScopeInput) {
                        if (cap >= 1) { ids[0] = kObjectID_Stream_Input; written = sizeof(AudioObjectID); }
                    } else if (inAddress->mScope == kAudioObjectPropertyScopeOutput) {
                        if (cap >= 1) { ids[0] = kObjectID_Stream_Output; written = sizeof(AudioObjectID); }
                    } else {
                        if (cap >= 1) { ids[0] = kObjectID_Stream_Input;  written += sizeof(AudioObjectID); }
                        if (cap >= 2) { ids[1] = kObjectID_Stream_Output; written += sizeof(AudioObjectID); }
                    }
                    break;
                }
                case kAudioObjectPropertyOwnedObjects: {
                    // Streams plus the volume/mute controls, so the HAL can find
                    // the controls that drive the system volume UI.
                    AudioObjectID* ids = (AudioObjectID*)outData;
                    UInt32 cap = inDataSize / sizeof(AudioObjectID);
                    AudioObjectID list[4];
                    UInt32 count = 0;
                    if (inAddress->mScope == kAudioObjectPropertyScopeInput) {
                        list[count++] = kObjectID_Stream_Input;
                    } else if (inAddress->mScope == kAudioObjectPropertyScopeOutput) {
                        list[count++] = kObjectID_Stream_Output;
                        list[count++] = kObjectID_Volume_Output;
                        list[count++] = kObjectID_Mute_Output;
                    } else {
                        list[count++] = kObjectID_Stream_Input;
                        list[count++] = kObjectID_Stream_Output;
                        list[count++] = kObjectID_Volume_Output;
                        list[count++] = kObjectID_Mute_Output;
                    }
                    for (UInt32 i = 0; i < count && i < cap; ++i) {
                        ids[i] = list[i];
                        written += sizeof(AudioObjectID);
                    }
                    break;
                }
                case kAudioObjectPropertyControlList: {
                    AudioObjectID* ids = (AudioObjectID*)outData;
                    UInt32 cap = inDataSize / sizeof(AudioObjectID);
                    if (cap >= 1) { ids[0] = kObjectID_Volume_Output; written += sizeof(AudioObjectID); }
                    if (cap >= 2) { ids[1] = kObjectID_Mute_Output;   written += sizeof(AudioObjectID); }
                    break;
                }
                case kAudioDevicePropertyDeviceUID:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, kDevice_UID, kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                case kAudioDevicePropertyModelUID:
                    *(CFStringRef*)outData = CFStringCreateWithCString(NULL, kDevice_ModelUID, kCFStringEncodingUTF8); written = sizeof(CFStringRef); break;
                case kAudioDevicePropertyTransportType: *(UInt32*)outData = kAudioDeviceTransportTypeVirtual; written = sizeof(UInt32); break;
                case kAudioDevicePropertyRelatedDevices: {
                    AudioObjectID* ids = (AudioObjectID*)outData;
                    if (inDataSize >= sizeof(AudioObjectID)) { ids[0] = kObjectID_Device; written = sizeof(AudioObjectID); }
                    break;
                }
                case kAudioDevicePropertyClockDomain:   *(UInt32*)outData = 0; written = sizeof(UInt32); break;
                case kAudioDevicePropertyDeviceIsAlive: *(UInt32*)outData = 1; written = sizeof(UInt32); break;
                case kAudioDevicePropertyDeviceIsRunning: *(UInt32*)outData = (gDevice_IOIsRunning > 0) ? 1 : 0; written = sizeof(UInt32); break;
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:       *(UInt32*)outData = 1; written = sizeof(UInt32); break;
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: *(UInt32*)outData = 1; written = sizeof(UInt32); break;
                case kAudioDevicePropertyLatency:       *(UInt32*)outData = 0; written = sizeof(UInt32); break;
                case kAudioDevicePropertySafetyOffset:  *(UInt32*)outData = 0; written = sizeof(UInt32); break;
                case kAudioDevicePropertyNominalSampleRate: *(Float64*)outData = gDevice_SampleRate; written = sizeof(Float64); break;
                case kAudioDevicePropertyAvailableNominalSampleRates: {
                    AudioValueRange* ranges = (AudioValueRange*)outData;
                    UInt32 cap = inDataSize / sizeof(AudioValueRange);
                    if (cap >= 1) { ranges[0].mMinimum = 44100.0; ranges[0].mMaximum = 44100.0; written += sizeof(AudioValueRange); }
                    if (cap >= 2) { ranges[1].mMinimum = 48000.0; ranges[1].mMaximum = 48000.0; written += sizeof(AudioValueRange); }
                    break;
                }
                case kAudioDevicePropertyIsHidden:      *(UInt32*)outData = 0; written = sizeof(UInt32); break;
                case kAudioDevicePropertyZeroTimeStampPeriod: *(UInt32*)outData = kRingBufferFrames; written = sizeof(UInt32); break;
                case kAudioDevicePropertyPreferredChannelsForStereo: {
                    UInt32* chans = (UInt32*)outData;
                    if (inDataSize >= 2 * sizeof(UInt32)) { chans[0] = 1; chans[1] = 2; written = 2 * sizeof(UInt32); }
                    break;
                }
                case kAudioDevicePropertyPreferredChannelLayout: {
                    AudioChannelLayout* layout = (AudioChannelLayout*)outData;
                    memset(layout, 0, inDataSize);
                    layout->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
                    layout->mChannelBitmap = 0;
                    layout->mNumberChannelDescriptions = kChannelsPerFrame;
                    layout->mChannelDescriptions[0].mChannelLabel = kAudioChannelLabel_Left;
                    layout->mChannelDescriptions[1].mChannelLabel = kAudioChannelLabel_Right;
                    written = offsetof(AudioChannelLayout, mChannelDescriptions) + kChannelsPerFrame * sizeof(AudioChannelDescription);
                    break;
                }
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        case kObjectID_Volume_Output:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass: *(AudioClassID*)outData = kAudioLevelControlClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:     *(AudioClassID*)outData = kAudioVolumeControlClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:     *(AudioObjectID*)outData = kObjectID_Device; written = sizeof(AudioObjectID); break;
                case kAudioControlPropertyScope:    *(AudioObjectPropertyScope*)outData = kAudioObjectPropertyScopeOutput; written = sizeof(AudioObjectPropertyScope); break;
                case kAudioControlPropertyElement:  *(AudioObjectPropertyElement*)outData = kAudioObjectPropertyElementMain; written = sizeof(AudioObjectPropertyElement); break;
                case kAudioLevelControlPropertyScalarValue:
                    pthread_mutex_lock(&gPlugIn_StateMutex);
                    *(Float32*)outData = gVolume_Scalar;
                    pthread_mutex_unlock(&gPlugIn_StateMutex);
                    written = sizeof(Float32); break;
                case kAudioLevelControlPropertyDecibelValue:
                    pthread_mutex_lock(&gPlugIn_StateMutex);
                    *(Float32*)outData = macSpeaker_ScalarToDB(gVolume_Scalar);
                    pthread_mutex_unlock(&gPlugIn_StateMutex);
                    written = sizeof(Float32); break;
                case kAudioLevelControlPropertyDecibelRange: {
                    AudioValueRange* range = (AudioValueRange*)outData;
                    range->mMinimum = kVolume_MinDB;
                    range->mMaximum = kVolume_MaxDB;
                    written = sizeof(AudioValueRange); break;
                }
                case kAudioLevelControlPropertyConvertScalarToDecibels:
                    *(Float32*)outData = macSpeaker_ScalarToDB(*(Float32*)outData);
                    written = sizeof(Float32); break;
                case kAudioLevelControlPropertyConvertDecibelsToScalar:
                    *(Float32*)outData = macSpeaker_DBToScalar(*(Float32*)outData);
                    written = sizeof(Float32); break;
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        case kObjectID_Mute_Output:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass: *(AudioClassID*)outData = kAudioBooleanControlClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:     *(AudioClassID*)outData = kAudioMuteControlClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:     *(AudioObjectID*)outData = kObjectID_Device; written = sizeof(AudioObjectID); break;
                case kAudioControlPropertyScope:    *(AudioObjectPropertyScope*)outData = kAudioObjectPropertyScopeOutput; written = sizeof(AudioObjectPropertyScope); break;
                case kAudioControlPropertyElement:  *(AudioObjectPropertyElement*)outData = kAudioObjectPropertyElementMain; written = sizeof(AudioObjectPropertyElement); break;
                case kAudioBooleanControlPropertyValue:
                    pthread_mutex_lock(&gPlugIn_StateMutex);
                    *(UInt32*)outData = gMute ? 1 : 0;
                    pthread_mutex_unlock(&gPlugIn_StateMutex);
                    written = sizeof(UInt32); break;
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;

        case kObjectID_Stream_Input:
        case kObjectID_Stream_Output: {
            Boolean isInput = (inObjectID == kObjectID_Stream_Input);
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:  *(AudioClassID*)outData = kAudioObjectClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyClass:      *(AudioClassID*)outData = kAudioStreamClassID; written = sizeof(AudioClassID); break;
                case kAudioObjectPropertyOwner:      *(AudioObjectID*)outData = kObjectID_Device; written = sizeof(AudioObjectID); break;
                case kAudioStreamPropertyIsActive:
                    *(UInt32*)outData = (isInput ? gStream_Input_IsActive : gStream_Output_IsActive) ? 1 : 0; written = sizeof(UInt32); break;
                case kAudioStreamPropertyDirection:  *(UInt32*)outData = isInput ? 1 : 0; written = sizeof(UInt32); break;
                case kAudioStreamPropertyTerminalType:
                    *(UInt32*)outData = isInput ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker; written = sizeof(UInt32); break;
                case kAudioStreamPropertyStartingChannel: *(UInt32*)outData = 1; written = sizeof(UInt32); break;
                case kAudioStreamPropertyLatency:    *(UInt32*)outData = 0; written = sizeof(UInt32); break;
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                    FillOutASBD((AudioStreamBasicDescription*)outData); written = sizeof(AudioStreamBasicDescription); break;
                case kAudioStreamPropertyAvailableVirtualFormats:
                case kAudioStreamPropertyAvailablePhysicalFormats: {
                    AudioStreamRangedDescription* formats = (AudioStreamRangedDescription*)outData;
                    UInt32 cap = inDataSize / sizeof(AudioStreamRangedDescription);
                    Float64 rates[2] = {44100.0, 48000.0};
                    for (UInt32 i = 0; i < 2 && i < cap; ++i) {
                        memset(&formats[i], 0, sizeof(AudioStreamRangedDescription));
                        formats[i].mFormat.mSampleRate = rates[i];
                        formats[i].mFormat.mFormatID = kAudioFormatLinearPCM;
                        formats[i].mFormat.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
                        formats[i].mFormat.mBytesPerPacket = kBytesPerFrame;
                        formats[i].mFormat.mFramesPerPacket = 1;
                        formats[i].mFormat.mBytesPerFrame = kBytesPerFrame;
                        formats[i].mFormat.mChannelsPerFrame = kChannelsPerFrame;
                        formats[i].mFormat.mBitsPerChannel = kBitsPerChannel;
                        formats[i].mSampleRateRange.mMinimum = rates[i];
                        formats[i].mSampleRateRange.mMaximum = rates[i];
                        written += sizeof(AudioStreamRangedDescription);
                    }
                    break;
                }
                default: return kAudioHardwareUnknownPropertyError;
            }
            break;
        }

        default:
            return kAudioHardwareBadObjectError;
    }

    *outDataSize = written;
    return kAudioHardwareNoError;
}

#pragma mark - SetPropertyData

static OSStatus macSpeaker_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, const void* inData) {
    #pragma unused(inDriver, inClientProcessID, inQualifierDataSize, inQualifierData)
    if (inAddress == NULL || inData == NULL) return kAudioHardwareIllegalOperationError;

    switch (inObjectID) {
        case kObjectID_Box:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyName: {
                    if (inDataSize >= sizeof(CFStringRef)) {
                        if (gBox_Name != NULL) CFRelease(gBox_Name);
                        gBox_Name = *(CFStringRef*)inData;
                        if (gBox_Name != NULL) CFRetain(gBox_Name);
                    }
                    return kAudioHardwareNoError;
                }
                case kAudioObjectPropertyIdentify:
                    return kAudioHardwareNoError;
                case kAudioBoxPropertyAcquired:
                    if (inDataSize >= sizeof(UInt32)) gBox_Acquired = (*(UInt32*)inData != 0);
                    return kAudioHardwareNoError;
            }
            return kAudioHardwareUnknownPropertyError;

        case kObjectID_Device:
            if (inAddress->mSelector == kAudioDevicePropertyNominalSampleRate) {
                if (inDataSize >= sizeof(Float64) && gPlugIn_Host != NULL) {
                    Float64 newRate = *(const Float64*)inData;
                    if (newRate == 44100.0 || newRate == 48000.0) {
                        gPlugIn_Host->RequestDeviceConfigurationChange(gPlugIn_Host, kObjectID_Device, (UInt64)newRate, NULL);
                    }
                }
                return kAudioHardwareNoError;
            }
            return kAudioHardwareUnknownPropertyError;

        case kObjectID_Volume_Output: {
            Float32 newScalar;
            if (inAddress->mSelector == kAudioLevelControlPropertyScalarValue && inDataSize >= sizeof(Float32)) {
                newScalar = *(const Float32*)inData;
            } else if (inAddress->mSelector == kAudioLevelControlPropertyDecibelValue && inDataSize >= sizeof(Float32)) {
                newScalar = macSpeaker_DBToScalar(*(const Float32*)inData);
            } else {
                return kAudioHardwareUnknownPropertyError;
            }
            if (newScalar < 0.0f) newScalar = 0.0f;
            if (newScalar > 1.0f) newScalar = 1.0f;

            pthread_mutex_lock(&gPlugIn_StateMutex);
            Boolean changed = (gVolume_Scalar != newScalar);
            gVolume_Scalar = newScalar;
            pthread_mutex_unlock(&gPlugIn_StateMutex);

            // Both representations move together, so notify for each.
            if (changed && gPlugIn_Host != NULL) {
                AudioObjectPropertyAddress changes[2] = {
                    { kAudioLevelControlPropertyScalarValue,  kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
                    { kAudioLevelControlPropertyDecibelValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain }
                };
                gPlugIn_Host->PropertiesChanged(gPlugIn_Host, kObjectID_Volume_Output, 2, changes);
            }
            return kAudioHardwareNoError;
        }

        case kObjectID_Mute_Output:
            if (inAddress->mSelector == kAudioBooleanControlPropertyValue && inDataSize >= sizeof(UInt32)) {
                Boolean newMute = (*(const UInt32*)inData != 0);
                pthread_mutex_lock(&gPlugIn_StateMutex);
                Boolean changed = (gMute != newMute);
                gMute = newMute;
                pthread_mutex_unlock(&gPlugIn_StateMutex);
                if (changed && gPlugIn_Host != NULL) {
                    AudioObjectPropertyAddress change =
                        { kAudioBooleanControlPropertyValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
                    gPlugIn_Host->PropertiesChanged(gPlugIn_Host, kObjectID_Mute_Output, 1, &change);
                }
                return kAudioHardwareNoError;
            }
            return kAudioHardwareUnknownPropertyError;

        case kObjectID_Stream_Input:
        case kObjectID_Stream_Output:
            switch (inAddress->mSelector) {
                case kAudioStreamPropertyIsActive:
                    if (inDataSize >= sizeof(UInt32)) {
                        Boolean active = (*(UInt32*)inData != 0);
                        if (inObjectID == kObjectID_Stream_Input) gStream_Input_IsActive = active;
                        else gStream_Output_IsActive = active;
                    }
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                    // We only support one fixed format; accept without change.
                    return kAudioHardwareNoError;
            }
            return kAudioHardwareUnknownPropertyError;
    }
    return kAudioHardwareBadObjectError;
}
