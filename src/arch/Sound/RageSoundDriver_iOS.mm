// iPad/iPhone sound driver (ios-port branch). Based on RageSoundDriver_AU
// (c) 2004-2007 Steve Checkoway, MIT-style license; see RageSoundDriver_AU.cpp.

#include "global.h"
#include "RageSoundDriver_iOS.h"
#include "RageLog.h"
#include "PrefsManager.h"
#include "archutils/Darwin/DarwinThreadHelpers.h"

#import <AVFoundation/AVFoundation.h>
#include <mach/mach_time.h>

REGISTER_SOUND_DRIVER_CLASS2( iOS, iOS );

static const UInt32 kChannelsPerFrame = 2;
static const UInt32 kBitsPerChannel = 32;
static const UInt32 kBytesPerFrame = kChannelsPerFrame * kBitsPerChannel / 8;

RageSoundDriver_iOS::RageSoundDriver_iOS(): m_fFramesPerHostTick(0), m_OutputUnit(nullptr),
	m_iSampleRate(0), m_bDone(false), m_bStarted(false), m_pIOThread(nullptr), m_pObservers(nullptr), m_Semaphore("Sound")
{
}

RString RageSoundDriver_iOS::Init()
{
	// Audio session: play even with the silent switch on, don't mix with other apps,
	// and ask for a small I/O buffer (lower latency for a rhythm game).
	AVAudioSession *session = [AVAudioSession sharedInstance];
	NSError *err = nil;
	if( ![session setCategory:AVAudioSessionCategoryPlayback error:&err] )
		LOG->Warn( "AVAudioSession setCategory failed: %s", err.localizedDescription.UTF8String );
	double fWantRate = PREFSMAN->m_iSoundPreferredSampleRate > 0 ? PREFSMAN->m_iSoundPreferredSampleRate : 48000;
	[session setPreferredSampleRate:fWantRate error:nil];
	[session setPreferredIOBufferDuration:0.005 error:nil];
	if( ![session setActive:YES error:&err] )
		return ssprintf( "AVAudioSession setActive failed: %s", err.localizedDescription.UTF8String );

	m_iSampleRate = int( session.sampleRate + 0.5 );
	if( m_iSampleRate <= 0 )
		m_iSampleRate = 48000;

	mach_timebase_info_data_t tb;
	mach_timebase_info( &tb );
	m_fFramesPerHostTick = m_iSampleRate * (double(tb.numer) / tb.denom) * 1e-9;

	AudioComponentDescription desc = {};
	desc.componentType = kAudioUnitType_Output;
	desc.componentSubType = kAudioUnitSubType_RemoteIO;
	desc.componentManufacturer = kAudioUnitManufacturer_Apple;

	AudioComponent comp = AudioComponentFindNext( nullptr, &desc );
	if( comp == nullptr )
		return "Failed to find the RemoteIO unit.";
	OSStatus error = AudioComponentInstanceNew( comp, &m_OutputUnit );
	if( error != noErr || m_OutputUnit == nullptr )
		return ssprintf( "Could not open the RemoteIO unit (%d).", int(error) );

	AURenderCallbackStruct input;
	input.inputProc = Render;
	input.inputProcRefCon = this;
	error = AudioUnitSetProperty( m_OutputUnit, kAudioUnitProperty_SetRenderCallback,
				      kAudioUnitScope_Input, 0, &input, sizeof(input) );
	if( error != noErr )
		return ssprintf( "Failed to set render callback (%d).", int(error) );

	AudioStreamBasicDescription fmt = {};
	fmt.mSampleRate = m_iSampleRate;
	fmt.mFormatID = kAudioFormatLinearPCM;
	fmt.mFormatFlags = kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
	fmt.mBytesPerPacket = kBytesPerFrame;
	fmt.mFramesPerPacket = 1;
	fmt.mBytesPerFrame = kBytesPerFrame;
	fmt.mChannelsPerFrame = kChannelsPerFrame;
	fmt.mBitsPerChannel = kBitsPerChannel;
	error = AudioUnitSetProperty( m_OutputUnit, kAudioUnitProperty_StreamFormat,
				      kAudioUnitScope_Input, 0, &fmt, sizeof(fmt) );
	if( error != noErr )
		return ssprintf( "Failed to set the stream format (%d).", int(error) );

	if( (error = AudioUnitInitialize(m_OutputUnit)) )
		return ssprintf( "Could not initialize RemoteIO (%d).", int(error) );

	StartDecodeThread();

	if( (error = AudioOutputUnitStart(m_OutputUnit)) )
		return ssprintf( "Could not start RemoteIO (%d).", int(error) );
	m_bStarted = true;

	// Phone calls, Siri, other apps and leaving the app stop the audio unit;
	// start it again when the interruption ends or the app is active again.
	AudioUnit unit = m_OutputUnit;
	void (^restart)(NSNotification *) = ^(NSNotification *note) {
		if( [note.name isEqualToString:AVAudioSessionInterruptionNotification] &&
		    [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeBegan )
			return;
		[[AVAudioSession sharedInstance] setActive:YES error:nil];
		AudioOutputUnitStart( unit );
	};
	NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
	m_pObservers = [@[
		[nc addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:nil usingBlock:restart],
		[nc addObserverForName:@"UIApplicationDidBecomeActiveNotification" object:nil queue:nil usingBlock:restart],
	] retain];	// this file is not ARC

	LOG->Info( "iOS sound: %d Hz, I/O buffer %.1f ms, output latency %.1f ms, route %s",
		m_iSampleRate, session.IOBufferDuration * 1000, session.outputLatency * 1000,
		session.currentRoute.outputs.firstObject.portName.UTF8String ?: "?" );
	return RString();
}

RageSoundDriver_iOS::~RageSoundDriver_iOS()
{
	if( m_pObservers )
	{
		NSArray *observers = (NSArray *) m_pObservers;
		for( id o in observers )
			[[NSNotificationCenter defaultCenter] removeObserver:o];
		[observers release];
		m_pObservers = nullptr;
	}
	if( !m_OutputUnit )
		return;
	if( m_bStarted )
	{
		m_bDone = true;
		m_Semaphore.Wait();
	}
	AudioUnitUninitialize( m_OutputUnit );
	AudioComponentInstanceDispose( m_OutputUnit );
	delete m_pIOThread;
}

int64_t RageSoundDriver_iOS::GetPosition() const
{
	return int64_t( m_fFramesPerHostTick * mach_absolute_time() );
}

void RageSoundDriver_iOS::SetupDecodingThread()
{
	const RString sError = SetThreadPrecedence( 0.75f );
	if( !sError.empty() )
		LOG->Warn( "Could not set precedence of the decoding thread: %s", sError.c_str() );
}

float RageSoundDriver_iOS::GetPlayLatency() const
{
	AVAudioSession *session = [AVAudioSession sharedInstance];
	return float( session.outputLatency + session.IOBufferDuration );
}

OSStatus RageSoundDriver_iOS::Render( void *inRefCon, AudioUnitRenderActionFlags *ioActionFlags,
	const AudioTimeStamp *inTimeStamp, UInt32 inBusNumber, UInt32 inNumberFrames, AudioBufferList *ioData )
{
	RageSoundDriver_iOS *This = (RageSoundDriver_iOS *)inRefCon;

	if( unlikely(This->m_pIOThread == nullptr) )
		This->m_pIOThread = new RageThreadRegister( "RemoteIO thread" );

	AudioBuffer &buf = ioData->mBuffers[0];
	int64_t now = int64_t( This->m_fFramesPerHostTick * mach_absolute_time() );
	int64_t next = int64_t( This->m_fFramesPerHostTick * inTimeStamp->mHostTime );

	This->Mix( (float *)buf.mData, inNumberFrames, next, now );
	if( unlikely(This->m_bDone) )
	{
		AudioOutputUnitStop( This->m_OutputUnit );
		This->m_Semaphore.Post();
	}
	return noErr;
}
