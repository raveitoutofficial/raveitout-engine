#ifndef RAGE_SOUND_DRIVER_IOS_H
#define RAGE_SOUND_DRIVER_IOS_H

// iPad/iPhone sound (ios-port branch): RemoteIO audio unit + AVAudioSession.
// Same shape as RageSoundDriver_AU, minus the macOS-only HAL device calls.

#include "RageSoundDriver.h"
#include "RageThreads.h"

#include <cstdint>
#include <AudioUnit/AudioUnit.h>

class RageSoundDriver_iOS: public RageSoundDriver
{
public:
	RageSoundDriver_iOS();
	RString Init();
	~RageSoundDriver_iOS();
	float GetPlayLatency() const;
	int GetSampleRate() const { return m_iSampleRate; }
	std::int64_t GetPosition() const;

protected:
	void SetupDecodingThread();

private:
	static OSStatus Render( void *inRefCon,
				AudioUnitRenderActionFlags *ioActionFlags,
				const AudioTimeStamp *inTimeStamp,
				UInt32 inBusNumber,
				UInt32 inNumberFrames,
				AudioBufferList *ioData );

	double m_fFramesPerHostTick;	// output frames per mach_absolute_time tick
	AudioUnit m_OutputUnit;
	int m_iSampleRate;
	bool m_bDone;
	bool m_bStarted;
	RageThreadRegister *m_pIOThread;
	void *m_pObservers;	// NSArray of notification observers (restart after interruptions)
	RageSemaphore m_Semaphore;
};

#endif
