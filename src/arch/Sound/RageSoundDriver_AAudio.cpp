// Android sound driver (android-port branch): AAudio, float stereo, low latency.

#include "global.h"
#include "RageSoundDriver_AAudio.h"
#include "RageLog.h"
#include "PrefsManager.h"

#include <pthread.h>
#include <sys/resource.h>
#include <time.h>

REGISTER_SOUND_DRIVER_CLASS2( AAudio, AAudio );

static int64_t MonotonicNanos()
{
	timespec ts;
	clock_gettime( CLOCK_MONOTONIC, &ts );
	return int64_t(ts.tv_sec) * 1000000000LL + ts.tv_nsec;
}

RageSoundDriver_AAudio::RageSoundDriver_AAudio(): m_pStream(nullptr), m_iSampleRate(48000),
	m_fLatency(0.f), m_pIOThread(nullptr), m_bShutdown(false)
{
}

RString RageSoundDriver_AAudio::OpenStream()
{
	AAudioStreamBuilder *b = nullptr;
	aaudio_result_t r = AAudio_createStreamBuilder( &b );
	if( r != AAUDIO_OK )
		return ssprintf( "AAudio_createStreamBuilder: %s", AAudio_convertResultToText(r) );
	AAudioStreamBuilder_setDirection( b, AAUDIO_DIRECTION_OUTPUT );
	AAudioStreamBuilder_setPerformanceMode( b, AAUDIO_PERFORMANCE_MODE_LOW_LATENCY );
	AAudioStreamBuilder_setSharingMode( b, AAUDIO_SHARING_MODE_EXCLUSIVE );
	AAudioStreamBuilder_setUsage( b, AAUDIO_USAGE_GAME );
	AAudioStreamBuilder_setContentType( b, AAUDIO_CONTENT_TYPE_MUSIC );
	AAudioStreamBuilder_setFormat( b, AAUDIO_FORMAT_PCM_FLOAT );
	AAudioStreamBuilder_setChannelCount( b, 2 );
	if( PREFSMAN->m_iSoundPreferredSampleRate > 0 )
		AAudioStreamBuilder_setSampleRate( b, PREFSMAN->m_iSoundPreferredSampleRate );
	AAudioStreamBuilder_setDataCallback( b, DataCallback, this );
	AAudioStreamBuilder_setErrorCallback( b, ErrorCallback, this );
	r = AAudioStreamBuilder_openStream( b, &m_pStream );
	AAudioStreamBuilder_delete( b );
	if( r != AAUDIO_OK )
		return ssprintf( "AAudio openStream: %s", AAudio_convertResultToText(r) );

	m_iSampleRate = AAudioStream_getSampleRate( m_pStream );
	// Two bursts of buffering: the usual low-latency setting.
	AAudioStream_setBufferSizeInFrames( m_pStream, AAudioStream_getFramesPerBurst(m_pStream) * 2 );
	return RString();
}

RString RageSoundDriver_AAudio::Init()
{
	RString sError = OpenStream();
	if( !sError.empty() )
		return sError;

	StartDecodeThread();

	aaudio_result_t r = AAudioStream_requestStart( m_pStream );
	if( r != AAUDIO_OK )
		return ssprintf( "AAudio requestStart: %s", AAudio_convertResultToText(r) );

	LOG->Info( "AAudio sound: %d Hz, burst %d frames, buffer %d frames, %s, %s",
		m_iSampleRate, AAudioStream_getFramesPerBurst(m_pStream),
		AAudioStream_getBufferSizeInFrames(m_pStream),
		AAudioStream_getSharingMode(m_pStream) == AAUDIO_SHARING_MODE_EXCLUSIVE ? "exclusive" : "shared",
		AAudioStream_getPerformanceMode(m_pStream) == AAUDIO_PERFORMANCE_MODE_LOW_LATENCY ? "low latency" : "normal" );
	return RString();
}

RageSoundDriver_AAudio::~RageSoundDriver_AAudio()
{
	m_bShutdown = true;
	if( m_pStream )
	{
		AAudioStream_requestStop( m_pStream );
		AAudioStream_close( m_pStream );
		m_pStream = nullptr;
	}
	delete m_pIOThread;
}

int64_t RageSoundDriver_AAudio::GetPosition() const
{
	return int64_t( MonotonicNanos() * 1e-9 * m_iSampleRate );
}

void RageSoundDriver_AAudio::SetupDecodingThread()
{
	setpriority( PRIO_PROCESS, 0, -10 );
}

aaudio_data_callback_result_t RageSoundDriver_AAudio::DataCallback( AAudioStream *stream, void *user,
	void *audioData, int32_t numFrames )
{
	RageSoundDriver_AAudio *This = (RageSoundDriver_AAudio *) user;
	if( unlikely(This->m_pIOThread == nullptr) )
		This->m_pIOThread = new RageThreadRegister( "AAudio thread" );

	const int64_t nowNs = MonotonicNanos();
	const double rate = This->m_iSampleRate;

	// When will the first frame of this buffer be heard? AAudio's timestamp
	// says when frame N was (or will be) presented; frames written so far is
	// the index of this buffer's first frame.
	int64_t heardNs = nowNs + int64_t( 2.0 * numFrames / rate * 1e9 );
	int64_t tsFrame = 0, tsNs = 0;
	if( AAudioStream_getTimestamp(stream, CLOCK_MONOTONIC, &tsFrame, &tsNs) == AAUDIO_OK )
	{
		const int64_t written = AAudioStream_getFramesWritten( stream );
		heardNs = tsNs + int64_t( (written - tsFrame) / rate * 1e9 );
	}
	This->m_fLatency.store( float((heardNs - nowNs) * 1e-9) );

	This->Mix( (float *) audioData, numFrames, int64_t(heardNs * 1e-9 * rate), int64_t(nowNs * 1e-9 * rate) );
	return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

// Headphones plugged/unplugged, Bluetooth connects, another app takes the
// exclusive stream: AAudio disconnects us. Reopen from a separate thread (the
// error callback must not close its own stream).
void RageSoundDriver_AAudio::ErrorCallback( AAudioStream *, void *user, aaudio_result_t error )
{
	RageSoundDriver_AAudio *This = (RageSoundDriver_AAudio *) user;
	if( error != AAUDIO_ERROR_DISCONNECTED || This->m_bShutdown )
		return;
	pthread_t t;
	pthread_create( &t, nullptr, RestartThread, This );
	pthread_detach( t );
}

void *RageSoundDriver_AAudio::RestartThread( void *p )
{
	RageSoundDriver_AAudio *This = (RageSoundDriver_AAudio *) p;
	if( This->m_pStream )
	{
		AAudioStream_requestStop( This->m_pStream );
		AAudioStream_close( This->m_pStream );
		This->m_pStream = nullptr;
	}
	if( This->m_bShutdown )
		return nullptr;
	const RString sError = This->OpenStream();
	if( sError.empty() )
		AAudioStream_requestStart( This->m_pStream );
	if( LOG )
		LOG->Info( "AAudio: output changed, stream reopened (%s, %d Hz)",
			sError.empty() ? "ok" : sError.c_str(), This->m_iSampleRate );
	return nullptr;
}

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
