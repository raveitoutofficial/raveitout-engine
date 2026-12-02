#ifndef RAGE_SOUND_DRIVER_AAUDIO_H
#define RAGE_SOUND_DRIVER_AAUDIO_H

// Android sound (android-port branch): an AAudio low-latency output stream.
// Same shape as RageSoundDriver_iOS: the stream's callback asks the engine's
// mixer for each buffer, timed against CLOCK_MONOTONIC (the engine clock).

#include "RageSoundDriver.h"
#include "RageThreads.h"

#include <atomic>
#include <cstdint>
#include <aaudio/AAudio.h>

class RageSoundDriver_AAudio: public RageSoundDriver
{
public:
	RageSoundDriver_AAudio();
	RString Init();
	~RageSoundDriver_AAudio();
	float GetPlayLatency() const { return m_fLatency.load(); }
	int GetSampleRate() const { return m_iSampleRate; }
	std::int64_t GetPosition() const;

protected:
	void SetupDecodingThread();

private:
	RString OpenStream();
	static aaudio_data_callback_result_t DataCallback( AAudioStream *stream, void *user, void *audioData, int32_t numFrames );
	static void ErrorCallback( AAudioStream *stream, void *user, aaudio_result_t error );
	static void *RestartThread( void *p );

	AAudioStream *m_pStream;
	int m_iSampleRate;
	std::atomic<float> m_fLatency;	// seconds from "mixed now" to "heard"
	RageThreadRegister *m_pIOThread;
	std::atomic<bool> m_bShutdown;
};

#endif

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
