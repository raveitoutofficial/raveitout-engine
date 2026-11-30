#import "global.h"
#import "RageDisplay_Metal.h"
#import "RageLog.h"
#import "RageMath.h"
#import "RageSurface.h"
#import "RageSurfaceUtils.h"
#import "RageTextureManager.h"
#import "RageTimer.h"
#import "RageUtil.h"
#import "PrefsManager.h"
#import "DisplaySpec.h"
#if defined(RIO_IOS)
#import "arch/LowLevelWindow/LowLevelWindow_iOS.h"
typedef LowLevelWindow_iOS MetalWindow;
#else
#import "arch/LowLevelWindow/LowLevelWindow_MacOSX.h"
typedef LowLevelWindow_MacOSX MetalWindow;
#endif

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Foundation/Foundation.h>

#include <map>
#include <vector>

/* ------------------------------------------------------------------------ *
 * Shaders (Metal Shading Language, compiled at startup).
 *
 * They reproduce the OpenGL fixed-function pipeline the engine was written
 * for: projection/modelview/texture matrices, vertex colour, up to two
 * texture units (modulate / add / glow), alpha test, one directional light
 * with GL-style materials, and GL_SPHERE_MAP texture generation.
 * ------------------------------------------------------------------------ */
static const char *g_sShaderSource = R"MSL(
#include <metal_stdlib>
using namespace metal;

struct Vert {
	packed_float3 p;
	packed_float3 n;
	packed_float2 t;
	packed_float2 tms;		// per-vertex texture-matrix scale (models)
	uchar4 c;				// r,g,b,a
};

struct VUniforms {
	float4x4 proj;
	float4x4 modelView;
	float4x4 texMatrix;
	float zBiasNear;		// depth range starts here (GL glDepthRange near)
	int lighting;
	int sphereMap0;
	int sphereMap1;
	float4 matEmissive, matAmbient, matDiffuse, matSpecular;
	float matShininess;
	int lightOn;
	float4 lightAmbient, lightDiffuse, lightSpecular;
	float4 lightDir;		// eye space, towards the light
};

struct VOut {
	float4 pos [[position]];
	float4 color;
	float4 spec;
	float2 uv0;
	float2 uv1;
};

static float2 SphereMapUV( float3 eyePos, float3 n )
{
	float3 u = normalize( eyePos );
	float3 r = reflect( u, n );
	float m = 2.0 * sqrt( r.x*r.x + r.y*r.y + (r.z+1.0)*(r.z+1.0) );
	return float2( r.x/m + 0.5, r.y/m + 0.5 );
}

vertex VOut vs_main( uint vid [[vertex_id]],
	const device Vert *verts [[buffer(0)]],
	constant VUniforms &u [[buffer(1)]] )
{
	Vert v = verts[vid];
	VOut o;
	float4 eye = u.modelView * float4( float3(v.p), 1.0 );
	float4 clip = u.proj * eye;
	// GL clip z is -w..w; Metal wants 0..w. Then apply the GL depth range
	// [zBiasNear, 1] that SetZBias sets.
	float z01 = (clip.z + clip.w) * 0.5;
	clip.z = u.zBiasNear * clip.w + z01 * (1.0 - u.zBiasNear);
	o.pos = clip;

	float3 n = normalize( (u.modelView * float4( float3(v.n), 0.0 )).xyz );
	float4 vc = float4( v.c ) / 255.0;
	o.spec = float4( 0.0 );
	if( u.lighting != 0 )
	{
		// GL fixed-function lighting, one directional light, infinite viewer.
		float4 c = u.matEmissive + u.matAmbient * float4( 0.2, 0.2, 0.2, 1.0 );
		if( u.lightOn != 0 )
		{
			float3 L = normalize( u.lightDir.xyz );
			float ndl = max( dot( n, L ), 0.0 );
			c += u.matAmbient * u.lightAmbient + u.matDiffuse * u.lightDiffuse * ndl;
			if( ndl > 0.0 )
			{
				float3 H = normalize( L + float3( 0.0, 0.0, 1.0 ) );
				float s = pow( max( dot( n, H ), 0.0 ), max( u.matShininess, 0.0001 ) );
				o.spec = u.matSpecular * u.lightSpecular * s;
			}
		}
		c.a = u.matDiffuse.a;
		o.color = clamp( c, 0.0, 1.0 );
	}
	else
	{
		o.color = vc;
	}

	float2 t = float2( v.t );
	float4 tt = u.texMatrix * float4( t, 0.0, 1.0 );
	float2 trans = float2( u.texMatrix[3][0], u.texMatrix[3][1] );
	float2 uv = tt.xy - trans + trans * float2( v.tms );
	float2 sphere = SphereMapUV( eye.xyz, n );
	o.uv0 = u.sphereMap0 != 0 ? (u.texMatrix * float4( sphere, 0.0, 1.0 )).xy : uv;
	o.uv1 = u.sphereMap1 != 0 ? sphere : uv;
	return o;
}

struct FUniforms {
	int texOn0, texOn1;
	int texMode0, texMode1;	// 0 modulate, 1 add, 2 glow
	int alphaTest;
};

static float4 Combine( float4 prev, float4 s, int mode )
{
	if( mode == 1 )			// GL_ADD
		return float4( prev.rgb + s.rgb, prev.a * s.a );
	if( mode == 2 )			// glow: diffuse colour, alpha = diffuse a * texture a
		return float4( prev.rgb, prev.a * s.a );
	return prev * s;		// GL_MODULATE
}

fragment float4 fs_main( VOut in [[stage_in]],
	constant FUniforms &f [[buffer(0)]],
	texture2d<float> tex0 [[texture(0)]], sampler smp0 [[sampler(0)]],
	texture2d<float> tex1 [[texture(1)]], sampler smp1 [[sampler(1)]] )
{
	float4 c = in.color;
	if( f.texOn0 != 0 )
		c = Combine( c, tex0.sample( smp0, in.uv0 ), f.texMode0 );
	if( f.texOn1 != 0 )
		c = Combine( c, tex1.sample( smp1, in.uv1 ), f.texMode1 );
	c.rgb += in.spec.rgb;	// GL adds specular after texturing (separate specular)
	if( f.alphaTest != 0 && c.a <= 0.01 )
		discard_fragment();
	return clamp( c, 0.0, 1.0 );
}
)MSL";

/* ------------------------------------------------------------------------ */

namespace
{
	struct MVert
	{
		float p[3];
		float n[3];
		float t[2];
		float tms[2];
		uint8_t c[4];	// r,g,b,a
	};

	struct VUniforms
	{
		RageMatrix proj, modelView, texMatrix;
		float zBiasNear;
		int lighting, sphereMap0, sphereMap1;
		float matEmissive[4], matAmbient[4], matDiffuse[4], matSpecular[4];
		float matShininess;
		int lightOn;
		float pad0[2];
		float lightAmbient[4], lightDiffuse[4], lightSpecular[4];
		float lightDir[4];
	};

	struct FUniforms
	{
		int texOn0, texOn1;
		int texMode0, texMode1;
		int alphaTest;
	};

	struct MTex
	{
		id<MTLTexture> tex;
		RagePixelFormat origFmt;
		bool bLinear;
		bool bWrap;
		bool bMips;
	};

	const int NUM_UNITS = 2;
	const NSUInteger FRAMES_IN_FLIGHT = 3;
	const NSUInteger VB_SIZE = 8 * 1024 * 1024;

	/* RGBA8 and BGRA8 are what Metal reads directly (little-endian byte order).
	 * The rest are listed so the engine can describe surfaces, but they're
	 * never reported as supported: CreateTexture converts them to RGBA8. */
	RageDisplay::RagePixelFormatDesc PIXEL_FORMAT_DESC[NUM_RagePixelFormat] = {
		{ 32, { 0x000000FF, 0x0000FF00, 0x00FF0000, 0xFF000000 } },	// RGBA8 (bytes R,G,B,A)
		{ 32, { 0x00FF0000, 0x0000FF00, 0x000000FF, 0xFF000000 } },	// BGRA8 (bytes B,G,R,A)
		{ 16, { 0xF000, 0x0F00, 0x00F0, 0x000F } },					// RGBA4
		{ 16, { 0xF800, 0x07C0, 0x003E, 0x0001 } },					// RGB5A1
		{ 16, { 0xF800, 0x07C0, 0x003E, 0x0000 } },					// RGB5
		{ 24, { 0x0000FF, 0x00FF00, 0xFF0000, 0x000000 } },			// RGB8
		{ 8,  { 0, 0, 0, 0 } },										// PAL
		{ 24, { 0xFF0000, 0x00FF00, 0x0000FF, 0x000000 } },			// BGR8
		{ 16, { 0x001F, 0x03E0, 0x7C00, 0x8000 } },					// A1BGR5
		{ 16, { 0x7C00, 0x03E0, 0x001F, 0x0000 } },					// X1RGB5
	};
}

static RageDisplay_Metal *g_pMetal = NULL;

struct RageDisplay_Metal::Impl
{
	MetalWindow *pWind = NULL;
	id<MTLDevice> device = nil;
	id<MTLCommandQueue> queue = nil;
	id<MTLLibrary> library = nil;
	id<MTLRenderPipelineState> pipelines[NUM_BlendMode] = {};
	std::map<int, id<MTLDepthStencilState>> depthStates;
	id<MTLSamplerState> samplers[2][2][2] = {};	// [linear][wrap][mips]
	id<MTLTexture> whiteTex = nil;

	// Offscreen frame (copied to the layer at the end of each frame).
	id<MTLTexture> colorTarget = nil;	// single-sample (MSAA resolves into it)
	id<MTLTexture> depthTarget = nil;
	id<MTLTexture> msColor = nil;		// multisample targets when MSAA is on
	int msaa = 1;						// samples per pixel (MSAASamples preference)
	int targetW = 0, targetH = 0;

	// Per-frame state.
	NSAutoreleasePool *framePool = nil;
	id<MTLCommandBuffer> cmd = nil;
	id<MTLRenderCommandEncoder> enc = nil;
	id<MTLCommandBuffer> lastCmd = nil;
	dispatch_semaphore_t inFlight = NULL;
	id<MTLBuffer> vbufs[FRAMES_IN_FLIGHT] = {};
	NSUInteger vbIndex = 0, vbOffset = 0;

	// Textures.
	std::map<unsigned, MTex> textures;
	/* Deleted textures wait here and are released when the next frame's
	 * command buffer completes (by then every earlier frame that could use them
	 * is done too). Never attach handlers to an already-committed buffer. */
	NSMutableArray *pendingRelease = nil;
	unsigned nextTex = 1;
	unsigned bound[NUM_UNITS] = {};
	TextureMode texMode[NUM_UNITS] = { TextureMode_Modulate, TextureMode_Modulate };
	bool sphere[NUM_UNITS] = {};

	// Render state.
	BlendMode blend = BLEND_NORMAL;
	bool zWrite = false;
	ZTestMode zTest = ZTEST_OFF;
	float zBias = 0;
	CullMode cull = CULL_NONE;
	bool alphaTest = true;
	bool lighting = false;
	RageColor matEmissive, matAmbient, matDiffuse, matSpecular;
	float matShininess = 0;
	RageColor unlitColor = RageColor(1,1,1,1);
	bool lightOn = false;
	RageColor lightAmbient, lightDiffuse, lightSpecular;
	RageVector3 lightDir = RageVector3(0,0,1);

	ActualVideoModeParams params;
};

/* ---- compiled geometry (3D models) ------------------------------------- */

class RageCompiledGeometryMetal: public RageCompiledGeometry
{
public:
	struct Mesh { std::vector<MVert> verts; };
	std::vector<Mesh> m_Meshes;	// already expanded to triangle lists

	void Allocate( const vector<msMesh> &vMeshes ) { m_Meshes.resize( vMeshes.size() ); }
	void Change( const vector<msMesh> &vMeshes )
	{
		m_Meshes.resize( vMeshes.size() );
		for( size_t i = 0; i < vMeshes.size(); ++i )
		{
			const msMesh &mesh = vMeshes[i];
			std::vector<MVert> &out = m_Meshes[i].verts;
			out.clear();
			out.reserve( mesh.Triangles.size() * 3 );
			for( const msTriangle &tri : mesh.Triangles )
			{
				for( int k = 0; k < 3; ++k )
				{
					const RageModelVertex &v = mesh.Vertices[ tri.nVertexIndices[k] ];
					MVert mv;
					mv.p[0] = v.p[0]; mv.p[1] = v.p[1]; mv.p[2] = v.p[2];
					mv.n[0] = v.n[0]; mv.n[1] = v.n[1]; mv.n[2] = v.n[2];
					mv.t[0] = v.t[0]; mv.t[1] = v.t[1];
					mv.tms[0] = v.TextureMatrixScale.x; mv.tms[1] = v.TextureMatrixScale.y;
					mv.c[0] = mv.c[1] = mv.c[2] = mv.c[3] = 255;
					out.push_back( mv );
				}
			}
		}
	}
	void Draw( int iMeshIndex ) const
	{
		const std::vector<MVert> &v = m_Meshes[iMeshIndex].verts;
		if( !v.empty() )
			g_pMetal->DrawModelTriangles( &v[0], (int) v.size() );
	}
};

/* ------------------------------------------------------------------------ */

RageDisplay_Metal::RageDisplay_Metal(): m( new Impl )
{
	g_pMetal = this;
}

RageDisplay_Metal::~RageDisplay_Metal()
{
	if( m->lastCmd )
		[m->lastCmd waitUntilCompleted];
	for( auto &t : m->textures )
		[t.second.tex release];
	for( auto &d : m->depthStates )
		[d.second release];
	for( int b = 0; b < NUM_BlendMode; ++b )
		[m->pipelines[b] release];
	for( int a = 0; a < 2; ++a ) for( int b = 0; b < 2; ++b ) for( int c = 0; c < 2; ++c )
		[m->samplers[a][b][c] release];
	for( NSUInteger i = 0; i < FRAMES_IN_FLIGHT; ++i )
		[m->vbufs[i] release];
	[m->lastCmd release];
	[m->pendingRelease release];
	[m->whiteTex release];
	[m->colorTarget release];
	[m->depthTarget release];
	[m->msColor release];
	[m->library release];
	[m->queue release];
	[m->device release];
	delete m->pWind;
	delete m;
	g_pMetal = NULL;
}

static MTLBlendFactor Factor( int f );

static void FillBlend( MTLRenderPipelineColorAttachmentDescriptor *ca, BlendMode mode )
{
	ca.blendingEnabled = YES;
	MTLBlendOperation op = MTLBlendOperationAdd;
	if( mode == BLEND_INVERT_DEST ) op = MTLBlendOperationSubtract;
	else if( mode == BLEND_SUBTRACT ) op = MTLBlendOperationReverseSubtract;
	ca.rgbBlendOperation = op;
	ca.alphaBlendOperation = op;

	MTLBlendFactor sRGB, dRGB, sA = MTLBlendFactorOne, dA = MTLBlendFactorOneMinusSourceAlpha;
	switch( mode )
	{
	case BLEND_NORMAL:		sRGB = MTLBlendFactorSourceAlpha; dRGB = MTLBlendFactorOneMinusSourceAlpha; break;
	case BLEND_ADD:			sRGB = MTLBlendFactorSourceAlpha; dRGB = MTLBlendFactorOne; break;
	case BLEND_SUBTRACT:	sRGB = MTLBlendFactorSourceAlpha; dRGB = MTLBlendFactorOneMinusSourceAlpha; break;
	case BLEND_MODULATE:	sRGB = MTLBlendFactorZero; dRGB = MTLBlendFactorSourceColor; break;
	case BLEND_COPY_SRC:	sRGB = MTLBlendFactorOne; dRGB = MTLBlendFactorZero; sA = MTLBlendFactorOne; dA = MTLBlendFactorZero; break;
	case BLEND_ALPHA_MASK:	sRGB = MTLBlendFactorZero; dRGB = MTLBlendFactorOne; sA = MTLBlendFactorZero; dA = MTLBlendFactorSourceAlpha; break;
	case BLEND_ALPHA_KNOCK_OUT: sRGB = MTLBlendFactorZero; dRGB = MTLBlendFactorOne; sA = MTLBlendFactorZero; dA = MTLBlendFactorOneMinusSourceAlpha; break;
	case BLEND_ALPHA_MULTIPLY: sRGB = MTLBlendFactorSourceAlpha; dRGB = MTLBlendFactorZero; break;
	case BLEND_WEIGHTED_MULTIPLY: sRGB = MTLBlendFactorDestinationColor; dRGB = MTLBlendFactorSourceColor; break;
	case BLEND_INVERT_DEST:	sRGB = MTLBlendFactorOne; dRGB = MTLBlendFactorOne; break;
	case BLEND_NO_EFFECT:	sRGB = MTLBlendFactorZero; dRGB = MTLBlendFactorOne; sA = MTLBlendFactorZero; dA = MTLBlendFactorOne; break;
	default:				sRGB = MTLBlendFactorSourceAlpha; dRGB = MTLBlendFactorOneMinusSourceAlpha; break;
	}
	ca.sourceRGBBlendFactor = sRGB;
	ca.destinationRGBBlendFactor = dRGB;
	ca.sourceAlphaBlendFactor = sA;
	ca.destinationAlphaBlendFactor = dA;
}

RString RageDisplay_Metal::Init( const VideoModeParams &p, bool bAllowUnacceleratedRenderer )
{
	@autoreleasepool
	{
		m->device = MTLCreateSystemDefaultDevice();
		if( m->device == nil )
			return "No Metal device is available.";

		m->queue = [m->device newCommandQueue];

		NSError *err = nil;
		MTLCompileOptions *opts = [[[MTLCompileOptions alloc] init] autorelease];
		m->library = [m->device newLibraryWithSource:[NSString stringWithUTF8String:g_sShaderSource] options:opts error:&err];
		if( m->library == nil )
			return ssprintf( "Metal shaders failed to compile: %s", err ? [[err localizedDescription] UTF8String] : "?" );

		// Anti-aliasing: MSAASamples preference (0/1 = off), limited to what the GPU supports.
		m->msaa = 1;
		for( int want = PREFSMAN->m_iMSAASamples.Get(); want > 1; want /= 2 )
			if( [m->device supportsTextureSampleCount:want] ) { m->msaa = want; break; }

		id<MTLFunction> vs = [[m->library newFunctionWithName:@"vs_main"] autorelease];
		id<MTLFunction> fs = [[m->library newFunctionWithName:@"fs_main"] autorelease];
		for( int b = 0; b < NUM_BlendMode; ++b )
		{
			MTLRenderPipelineDescriptor *d = [[[MTLRenderPipelineDescriptor alloc] init] autorelease];
			d.vertexFunction = vs;
			d.fragmentFunction = fs;
			d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
			d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
			d.rasterSampleCount = m->msaa;
			FillBlend( d.colorAttachments[0], (BlendMode) b );
			m->pipelines[b] = [m->device newRenderPipelineStateWithDescriptor:d error:&err];
			if( m->pipelines[b] == nil )
				return ssprintf( "Metal pipeline %d failed: %s", b, err ? [[err localizedDescription] UTF8String] : "?" );
		}

		for( int lin = 0; lin < 2; ++lin ) for( int wrap = 0; wrap < 2; ++wrap ) for( int mips = 0; mips < 2; ++mips )
		{
			MTLSamplerDescriptor *sd = [[[MTLSamplerDescriptor alloc] init] autorelease];
			sd.minFilter = sd.magFilter = lin ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
			sd.mipFilter = mips ? (lin ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest) : MTLSamplerMipFilterNotMipmapped;
			sd.sAddressMode = sd.tAddressMode = wrap ? MTLSamplerAddressModeRepeat : MTLSamplerAddressModeClampToEdge;
			// Mipmapped images (e.g. wheel jackets) get anisotropic filtering so
			// they stay sharp and don't shimmer when turned at an angle.
			if( lin && mips )
				sd.maxAnisotropy = 8;
			m->samplers[lin][wrap][mips] = [m->device newSamplerStateWithDescriptor:sd];
		}

		{
			MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:1 height:1 mipmapped:NO];
			m->whiteTex = [m->device newTextureWithDescriptor:td];
			const uint8_t white[4] = { 255, 255, 255, 255 };
			[m->whiteTex replaceRegion:MTLRegionMake2D(0,0,1,1) mipmapLevel:0 withBytes:white bytesPerRow:4];
		}

		for( NSUInteger i = 0; i < FRAMES_IN_FLIGHT; ++i )
			m->vbufs[i] = [m->device newBufferWithLength:VB_SIZE options:MTLResourceStorageModeShared];
		m->inFlight = dispatch_semaphore_create( FRAMES_IN_FLIGHT );
		m->pendingRelease = [[NSMutableArray alloc] init];

		m->pWind = new MetalWindow( true );
	}

	bool bIgnore = false;
	RString sError = SetVideoMode( p, bIgnore );
	if( sError != "" )
		return sError;

	LOG->Info( "Metal device: %s, MSAA %dx", [[m->device name] UTF8String], m->msaa );
	return RString();
}

RString RageDisplay_Metal::TryVideoMode( const VideoModeParams &p, bool &bNewDeviceOut )
{
	RString err = m->pWind->TryVideoMode( p, bNewDeviceOut );
	if( err != "" )
		return err;
	CAMetalLayer *layer = (CAMetalLayer *) m->pWind->GetMetalLayer();
	if( layer == nil )
		return "Metal: the window has no Metal layer.";
	dispatch_sync( dispatch_get_main_queue(), ^{ layer.device = m->device; } );
	// The textures stay valid (same device), so never ask for a texture reload.
	bNewDeviceOut = false;
	ResolutionChanged();
	return RString();
}

void RageDisplay_Metal::GetDisplaySpecs( DisplaySpecs &out ) const
{
	m->pWind->GetDisplaySpecs( out );
}

ActualVideoModeParams RageDisplay_Metal::GetActualVideoModeParams() const
{
	return m->pWind->GetActualVideoModeParams();
}

void RageDisplay_Metal::ResolutionChanged()
{
	RageDisplay::ResolutionChanged();
}

const RageDisplay::RagePixelFormatDesc *RageDisplay_Metal::GetPixelFormatDesc( RagePixelFormat pf ) const
{
	ASSERT( pf >= 0 && pf < NUM_RagePixelFormat );
	return &PIXEL_FORMAT_DESC[pf];
}

bool RageDisplay_Metal::SupportsTextureFormat( RagePixelFormat pixfmt, bool realtime )
{
	return pixfmt == RagePixelFormat_RGBA8 || pixfmt == RagePixelFormat_BGRA8;
}

int RageDisplay_Metal::GetMaxTextureSize() const { return 8192; }
/* Same as RageDisplay_OGL, which reports 1 even with multitexture: models
 * then draw their additive layer (e.g. a sphere-mapped shine) as a separate
 * BLEND_ADD pass. The 2-unit path in Model.cpp would multiply the arrow's
 * alpha by the shine texture's alpha. */
int RageDisplay_Metal::GetNumTextureUnits() { return 1; }

/* ---- frame ------------------------------------------------------------- */

static void EnsureTargets( RageDisplay_Metal::Impl *m, int w, int h )
{
	if( w < 1 ) w = 1;
	if( h < 1 ) h = 1;
	if( m->colorTarget && m->targetW == w && m->targetH == h )
		return;
	[m->colorTarget release];
	[m->depthTarget release];
	[m->msColor release];
	m->msColor = nil;
	MTLTextureDescriptor *cd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
	cd.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
	cd.storageMode = MTLStorageModePrivate;
	m->colorTarget = [m->device newTextureWithDescriptor:cd];
	MTLTextureDescriptor *dd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:w height:h mipmapped:NO];
	dd.usage = MTLTextureUsageRenderTarget;
	dd.storageMode = MTLStorageModePrivate;
	if( m->msaa > 1 )
	{
		// Multisample colour + depth; the colour resolves into colorTarget.
		MTLTextureDescriptor *md = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
		md.textureType = MTLTextureType2DMultisample;
		md.sampleCount = m->msaa;
		md.usage = MTLTextureUsageRenderTarget;
		md.storageMode = MTLStorageModePrivate;
		m->msColor = [m->device newTextureWithDescriptor:md];
		dd.textureType = MTLTextureType2DMultisample;
		dd.sampleCount = m->msaa;
	}
	m->depthTarget = [m->device newTextureWithDescriptor:dd];
	m->targetW = w;
	m->targetH = h;
}

static void StartPass( RageDisplay_Metal::Impl *m, bool bClearColor, bool bClearDepth )
{
	MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
	rp.colorAttachments[0].loadAction = bClearColor ? MTLLoadActionClear : MTLLoadActionLoad;
	rp.colorAttachments[0].clearColor = MTLClearColorMake( 0, 0, 0, 0 );
	if( m->msColor )
	{
		// Draw multisampled; resolve (average) into colorTarget at the end of the
		// pass, and keep the samples in case ClearZBuffer starts another pass.
		rp.colorAttachments[0].texture = m->msColor;
		rp.colorAttachments[0].resolveTexture = m->colorTarget;
		rp.colorAttachments[0].storeAction = MTLStoreActionStoreAndMultisampleResolve;
	}
	else
	{
		rp.colorAttachments[0].texture = m->colorTarget;
		rp.colorAttachments[0].storeAction = MTLStoreActionStore;
	}
	rp.depthAttachment.texture = m->depthTarget;
	rp.depthAttachment.loadAction = bClearDepth ? MTLLoadActionClear : MTLLoadActionLoad;
	rp.depthAttachment.clearDepth = 1.0;
	rp.depthAttachment.storeAction = MTLStoreActionStore;
	m->enc = [[m->cmd renderCommandEncoderWithDescriptor:rp] retain];
	[m->enc setFrontFacingWinding:MTLWindingCounterClockwise];
	MTLViewport vp = { 0, 0, (double) m->targetW, (double) m->targetH, 0, 1 };
	[m->enc setViewport:vp];
}

bool RageDisplay_Metal::BeginFrame()
{
	m->framePool = [[NSAutoreleasePool alloc] init];
	dispatch_semaphore_wait( m->inFlight, DISPATCH_TIME_FOREVER );

	const ActualVideoModeParams p = m->pWind->GetActualVideoModeParams();
	EnsureTargets( m, p.windowWidth, p.windowHeight );

	m->vbIndex = (m->vbIndex + 1) % FRAMES_IN_FLIGHT;
	m->vbOffset = 0;
	m->cmd = [[m->queue commandBuffer] retain];
	StartPass( m, true, true );

	return RageDisplay::BeginFrame();
}

void RageDisplay_Metal::EndFrame()
{
	[m->enc endEncoding];
	[m->enc release];
	m->enc = nil;

	// Work time for the FPS/timing log: measured before any waiting (as
	// RageDisplay_OGL does), so pacing isn't counted as work.
	static RageTimer s_AfterSwap;
	RageDisplay::NoteFrameWork( s_AfterSwap.PeekDeltaTime(), GetActualVideoModeParams().rate );

	// Pace to the display's real refresh (as RageDisplay_OGL does): never
	// present faster than the screen can show.
	FrameLimitBeforeVsync( GetActualVideoModeParams().rate );
	m->pWind->WaitForVsync();

	CAMetalLayer *layer = (CAMetalLayer *) m->pWind->GetMetalLayer();
	id<CAMetalDrawable> drawable = [layer nextDrawable];
	if( drawable )
	{
		id<MTLTexture> dst = drawable.texture;
		if( (int) dst.width == m->targetW && (int) dst.height == m->targetH )
		{
			id<MTLBlitCommandEncoder> blit = [m->cmd blitCommandEncoder];
			[blit copyFromTexture:m->colorTarget toTexture:dst];
			[blit endEncoding];
		}
		[m->cmd presentDrawable:drawable];
	}

	dispatch_semaphore_t sem = m->inFlight;
	NSMutableArray *toFree = m->pendingRelease;	// textures deleted since the last frame
	m->pendingRelease = [[NSMutableArray alloc] init];
	[m->cmd addCompletedHandler:^(id<MTLCommandBuffer>) {
		[toFree release];
		dispatch_semaphore_signal( sem );
	}];
	[m->cmd commit];
	[m->lastCmd release];
	m->lastCmd = m->cmd;	// keep the reference for screenshots / shutdown
	m->cmd = nil;

	FrameLimitAfterVsync();
	s_AfterSwap.Touch();

	m->pWind->Update();

	[m->framePool drain];
	m->framePool = nil;
	RageDisplay::EndFrame();
}

/* ---- drawing ----------------------------------------------------------- */

static id<MTLDepthStencilState> DepthState( RageDisplay_Metal::Impl *m )
{
	// GL semantics: with the depth test off, nothing is written either.
	const bool bTest = m->zTest != ZTEST_OFF;
	const int key = (int) m->zTest * 2 + (m->zWrite ? 1 : 0);
	auto it = m->depthStates.find( key );
	if( it != m->depthStates.end() )
		return it->second;
	MTLDepthStencilDescriptor *d = [[[MTLDepthStencilDescriptor alloc] init] autorelease];
	switch( m->zTest )
	{
	case ZTEST_WRITE_ON_PASS: d.depthCompareFunction = MTLCompareFunctionLessEqual; break;
	case ZTEST_WRITE_ON_FAIL: d.depthCompareFunction = MTLCompareFunctionGreater; break;
	default:                  d.depthCompareFunction = MTLCompareFunctionAlways; break;
	}
	d.depthWriteEnabled = (bTest && m->zWrite) ? YES : NO;
	id<MTLDepthStencilState> s = [m->device newDepthStencilStateWithDescriptor:d];
	m->depthStates[key] = s;
	return s;
}

static void ColorOf( const RageColor &c, float out[4] ) { out[0] = c.r; out[1] = c.g; out[2] = c.b; out[3] = c.a; }

void RageDisplay_Metal::DrawModelTriangles( const void *pVerts, int iNumVerts )
{
	if( m->enc == nil || iNumVerts <= 0 )
		return;

	const NSUInteger bytes = (NSUInteger) iNumVerts * sizeof(MVert);
	id<MTLBuffer> vb = m->vbufs[m->vbIndex];
	NSUInteger offset = (m->vbOffset + 15) & ~(NSUInteger) 15;
	if( offset + bytes <= VB_SIZE )
	{
		memcpy( (uint8_t *) [vb contents] + offset, pVerts, bytes );
		m->vbOffset = offset + bytes;
		[m->enc setVertexBuffer:vb offset:offset atIndex:0];
	}
	else if( bytes <= 4096 )
	{
		[m->enc setVertexBytes:pVerts length:bytes atIndex:0];
	}
	else
	{
		id<MTLBuffer> tmp = [[m->device newBufferWithBytes:pVerts length:bytes options:MTLResourceStorageModeShared] autorelease];
		[m->enc setVertexBuffer:tmp offset:0 atIndex:0];
	}

	VUniforms vu;
	memset( &vu, 0, sizeof(vu) );
	RageMatrixMultiply( &vu.proj, GetCentering(), GetProjectionTop() );
	RageMatrixMultiply( &vu.modelView, GetViewTop(), GetWorldTop() );
	vu.texMatrix = *GetTextureTop();
	vu.zBiasNear = 0.05f * m->zBias;
	vu.lighting = m->lighting ? 1 : 0;
	vu.sphereMap0 = m->sphere[0] ? 1 : 0;
	vu.sphereMap1 = m->sphere[1] ? 1 : 0;
	ColorOf( m->matEmissive, vu.matEmissive );
	ColorOf( m->matAmbient, vu.matAmbient );
	ColorOf( m->matDiffuse, vu.matDiffuse );
	ColorOf( m->matSpecular, vu.matSpecular );
	vu.matShininess = m->matShininess;
	vu.lightOn = m->lightOn ? 1 : 0;
	ColorOf( m->lightAmbient, vu.lightAmbient );
	ColorOf( m->lightDiffuse, vu.lightDiffuse );
	ColorOf( m->lightSpecular, vu.lightSpecular );
	vu.lightDir[0] = m->lightDir.x; vu.lightDir[1] = m->lightDir.y; vu.lightDir[2] = m->lightDir.z; vu.lightDir[3] = 0;
	[m->enc setVertexBytes:&vu length:sizeof(vu) atIndex:1];

	FUniforms fu;
	memset( &fu, 0, sizeof(fu) );
	for( int u = 0; u < NUM_UNITS; ++u )
	{
		id<MTLTexture> t = m->whiteTex;
		id<MTLSamplerState> s = m->samplers[0][0][0];
		auto it = m->textures.find( m->bound[u] );
		const bool bOn = m->bound[u] != 0 && it != m->textures.end();
		if( bOn )
		{
			t = it->second.tex;
			s = m->samplers[it->second.bLinear][it->second.bWrap][it->second.bMips];
		}
		const int mode = m->texMode[u] == TextureMode_Add ? 1 : (m->texMode[u] == TextureMode_Glow ? 2 : 0);
		if( u == 0 ) { fu.texOn0 = bOn; fu.texMode0 = mode; }
		else         { fu.texOn1 = bOn; fu.texMode1 = mode; }
		[m->enc setFragmentTexture:t atIndex:u];
		[m->enc setFragmentSamplerState:s atIndex:u];
	}
	fu.alphaTest = m->alphaTest ? 1 : 0;
	[m->enc setFragmentBytes:&fu length:sizeof(fu) atIndex:0];

	[m->enc setRenderPipelineState:m->pipelines[m->blend]];
	[m->enc setDepthStencilState:DepthState( m )];
	[m->enc setCullMode:( m->cull == CULL_BACK ? MTLCullModeBack : (m->cull == CULL_FRONT ? MTLCullModeFront : MTLCullModeNone) )];
	[m->enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:iNumVerts];
	// No StatsAddVerts here: RageDisplay's Draw* wrappers already count, the
	// same way for every renderer, so the VPF figure matches OpenGL's.
}

static void ToMVert( const RageSpriteVertex &v, MVert &o )
{
	o.p[0] = v.p.x; o.p[1] = v.p.y; o.p[2] = v.p.z;
	o.n[0] = v.n.x; o.n[1] = v.n.y; o.n[2] = v.n.z;
	o.t[0] = v.t.x; o.t[1] = v.t.y;
	o.tms[0] = 1; o.tms[1] = 1;
	o.c[0] = v.c.r; o.c[1] = v.c.g; o.c[2] = v.c.b; o.c[3] = v.c.a;
}

/* Sprite draws use vertex colours, never the model lighting path. */
static std::vector<MVert> g_Scratch;

static void Emit( const RageSpriteVertex v[], const int *idx, int n )
{
	for( int i = 0; i < n; ++i )
	{
		MVert mv;
		ToMVert( v[idx[i]], mv );
		g_Scratch.push_back( mv );
	}
}

#define FLUSH_SPRITES() do { \
	const bool bLit = m->lighting; m->lighting = false; \
	if( !g_Scratch.empty() ) DrawModelTriangles( &g_Scratch[0], (int) g_Scratch.size() ); \
	m->lighting = bLit; } while(0)

void RageDisplay_Metal::DrawQuadsInternal( const RageSpriteVertex v[], int iNumVerts )
{
	g_Scratch.clear();
	for( int i = 0; i + 3 < iNumVerts; i += 4 )
	{
		const int idx[6] = { i, i+1, i+2, i, i+2, i+3 };
		Emit( v, idx, 6 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_Metal::DrawQuadStripInternal( const RageSpriteVertex v[], int iNumVerts )
{
	g_Scratch.clear();
	for( int i = 0; i + 3 < iNumVerts; i += 2 )
	{
		const int idx[6] = { i, i+1, i+2, i+1, i+3, i+2 };
		Emit( v, idx, 6 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_Metal::DrawSymmetricQuadStripInternal( const RageSpriteVertex v[], int iNumVerts )
{
	// Vertices come in rows of 3 (left, middle, right); each pair of rows is
	// 4 triangles meeting at the middle column (same as RageDisplay_OGL).
	g_Scratch.clear();
	for( int i = 0; i + 5 < iNumVerts; i += 3 )
	{
		const int idx[12] = { i+1, i+3, i, i+1, i+4, i+3, i+1, i+5, i+4, i+1, i+2, i+5 };	// same order as RageDisplay_OGL
		Emit( v, idx, 12 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_Metal::DrawFanInternal( const RageSpriteVertex v[], int iNumVerts )
{
	g_Scratch.clear();
	for( int i = 1; i + 1 < iNumVerts; ++i )
	{
		const int idx[3] = { 0, i, i+1 };
		Emit( v, idx, 3 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_Metal::DrawStripInternal( const RageSpriteVertex v[], int iNumVerts )
{
	g_Scratch.clear();
	for( int i = 0; i + 2 < iNumVerts; ++i )
	{
		// Keep the winding consistent, as GL_TRIANGLE_STRIP does.
		const int idx[3] = { i, (i & 1) ? i+2 : i+1, (i & 1) ? i+1 : i+2 };
		Emit( v, idx, 3 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_Metal::DrawTrianglesInternal( const RageSpriteVertex v[], int iNumVerts )
{
	g_Scratch.clear();
	for( int i = 0; i + 2 < iNumVerts; i += 3 )
	{
		const int idx[3] = { i, i+1, i+2 };
		Emit( v, idx, 3 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_Metal::DrawCompiledGeometryInternal( const RageCompiledGeometry *p, int iMeshIndex )
{
	// Unlit models take their colour from SetMaterial (as GL's glColor).
	const RageColor saved = m->matDiffuse;
	const bool bLit = m->lighting;
	if( !bLit )
	{
		// Feed the unlit colour through the lighting path with only an emissive term.
		RageColor e = m->matEmissive, a = m->matAmbient, d = m->matDiffuse, s = m->matSpecular;
		const bool bLightOn = m->lightOn;
		m->lighting = true; m->lightOn = false;
		m->matEmissive = m->unlitColor;
		m->matAmbient = RageColor( 0, 0, 0, 1 );
		m->matDiffuse = RageColor( 0, 0, 0, m->unlitColor.a );
		m->matSpecular = RageColor( 0, 0, 0, 1 );
		p->Draw( iMeshIndex );
		m->matEmissive = e; m->matAmbient = a; m->matDiffuse = d; m->matSpecular = s;
		m->lighting = false; m->lightOn = bLightOn;
	}
	else
	{
		p->Draw( iMeshIndex );
	}
	m->matDiffuse = saved;
}

RageCompiledGeometry *RageDisplay_Metal::CreateCompiledGeometry() { return new RageCompiledGeometryMetal; }
void RageDisplay_Metal::DeleteCompiledGeometry( RageCompiledGeometry *p ) { delete p; }

/* ---- textures ---------------------------------------------------------- */

/* The engine doesn't always hand us pixels in the format it names (e.g.
 * RageBitmapTexture passes 24-bit images untouched with pixfmt RGBA8;
 * RageDisplay_OGL inspects the masks itself). So look at the surface's real
 * layout: use it directly if it's RGBA8 or BGRA8, otherwise convert to RGBA8. */
static bool MasksMatch( const RageSurface *img, RagePixelFormat f )
{
	const RageDisplay::RagePixelFormatDesc &d = PIXEL_FORMAT_DESC[f];
	return img->format->BitsPerPixel == d.bpp &&
		img->format->Mask[0] == d.masks[0] && img->format->Mask[1] == d.masks[1] &&
		img->format->Mask[2] == d.masks[2] && img->format->Mask[3] == d.masks[3];
}

static RageSurface *ToMetalLayout( RageSurface *img, MTLPixelFormat &mfOut, bool &bOwned )
{
	bOwned = false;
	if( MasksMatch( img, RagePixelFormat_RGBA8 ) ) { mfOut = MTLPixelFormatRGBA8Unorm; return img; }
	if( MasksMatch( img, RagePixelFormat_BGRA8 ) ) { mfOut = MTLPixelFormatBGRA8Unorm; return img; }
	const RageDisplay::RagePixelFormatDesc &d = PIXEL_FORMAT_DESC[RagePixelFormat_RGBA8];
	RageSurface *out = NULL;
	RageSurfaceUtils::ConvertSurface( img, out, img->w, img->h, d.bpp, d.masks[0], d.masks[1], d.masks[2], d.masks[3] );
	bOwned = true;
	mfOut = MTLPixelFormatRGBA8Unorm;
	return out;
}

unsigned RageDisplay_Metal::CreateTexture( RagePixelFormat pixfmt, RageSurface *img, bool bGenerateMipMaps )
{
	bool bOwned;
	MTLPixelFormat mf;
	RageSurface *src = ToMetalLayout( img, mf, bOwned );

	/* Like RageDisplay_OGL: the texture is rounded up to power-of-two sizes and
	 * the image goes in its top-left corner. Callers rely on this: e.g. a
	 * 1280x720 movie gets a 2048x1024 texture and is drawn with texture
	 * coordinates 0..0.625 x 0..0.703. A texture of the image's exact size
	 * would show only part of the frame, stretched. */
	MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:mf
		width:power_of_two(src->w) height:power_of_two(src->h) mipmapped:bGenerateMipMaps];
	td.usage = MTLTextureUsageShaderRead;
	id<MTLTexture> tex = [m->device newTextureWithDescriptor:td];
	[tex replaceRegion:MTLRegionMake2D(0, 0, src->w, src->h) mipmapLevel:0 withBytes:src->pixels bytesPerRow:src->pitch];
	if( bOwned )
		delete src;

	if( bGenerateMipMaps && tex.mipmapLevelCount > 1 )
	{
		@autoreleasepool
		{
			id<MTLCommandBuffer> c = [m->queue commandBuffer];
			id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
			[b generateMipmapsForTexture:tex];
			[b endEncoding];
			[c commit];
		}
	}

	MTex t;
	t.tex = tex;
	t.origFmt = pixfmt;
	t.bLinear = true;
	t.bWrap = false;
	t.bMips = bGenerateMipMaps && tex.mipmapLevelCount > 1;
	const unsigned h = m->nextTex++;
	m->textures[h] = t;
	return h;
}

void RageDisplay_Metal::UpdateTexture( unsigned iTexHandle, RageSurface *img, int xoffset, int yoffset, int width, int height )
{
	auto it = m->textures.find( iTexHandle );
	if( it == m->textures.end() )
		return;
	bool bOwned;
	MTLPixelFormat mf;
	RageSurface *src = ToMetalLayout( img, mf, bOwned );
	if( mf != it->second.tex.pixelFormat )
	{
		// Keep the texture's layout (e.g. a BGRA texture updated with RGBA data).
		if( bOwned ) delete src;
		const RageDisplay::RagePixelFormatDesc &d = PIXEL_FORMAT_DESC[ it->second.tex.pixelFormat == MTLPixelFormatBGRA8Unorm ? RagePixelFormat_BGRA8 : RagePixelFormat_RGBA8 ];
		src = NULL;
		RageSurfaceUtils::ConvertSurface( img, src, img->w, img->h, d.bpp, d.masks[0], d.masks[1], d.masks[2], d.masks[3] );
		bOwned = true;
	}
	[it->second.tex replaceRegion:MTLRegionMake2D(xoffset, yoffset, width, height) mipmapLevel:0 withBytes:src->pixels bytesPerRow:src->pitch];
	if( bOwned )
		delete src;
}

void RageDisplay_Metal::DeleteTexture( unsigned iTexHandle )
{
	auto it = m->textures.find( iTexHandle );
	if( it == m->textures.end() )
		return;
	// A frame in flight may still use it; release once the GPU is done.
	id<MTLTexture> tex = it->second.tex;
	m->textures.erase( it );
	for( int u = 0; u < NUM_UNITS; ++u )
		if( m->bound[u] == iTexHandle ) m->bound[u] = 0;
	[m->pendingRelease addObject:tex];	// the array keeps it alive until the GPU is done
	[tex release];
}

void RageDisplay_Metal::ClearAllTextures()
{
	// Like RageDisplay_OGL: unbind only. Texture modes and sphere mapping are
	// left alone (Model's glow pass sets TextureMode_Glow before calling this).
	for( int u = 0; u < NUM_UNITS; ++u )
		m->bound[u] = 0;
}

void RageDisplay_Metal::SetTexture( TextureUnit tu, unsigned iTexture )
{
	if( tu < NUM_UNITS ) m->bound[tu] = iTexture;
}

void RageDisplay_Metal::SetTextureMode( TextureUnit tu, TextureMode tm )
{
	if( tu < NUM_UNITS ) m->texMode[tu] = tm;
}

void RageDisplay_Metal::SetTextureWrapping( TextureUnit tu, bool b )
{
	if( tu >= NUM_UNITS ) return;
	auto it = m->textures.find( m->bound[tu] );
	if( it != m->textures.end() ) it->second.bWrap = b;
}

void RageDisplay_Metal::SetTextureFiltering( TextureUnit tu, bool b )
{
	if( tu >= NUM_UNITS ) return;
	auto it = m->textures.find( m->bound[tu] );
	if( it != m->textures.end() ) it->second.bLinear = b;
}

void RageDisplay_Metal::SetSphereEnvironmentMapping( TextureUnit tu, bool b )
{
	if( tu < NUM_UNITS ) m->sphere[tu] = b;
}

void RageDisplay_Metal::SetCelShaded( int stage ) { /* Phase 2 */ }

/* ---- render state ------------------------------------------------------ */

void RageDisplay_Metal::SetBlendMode( BlendMode mode ) { if( mode >= 0 && mode < NUM_BlendMode ) m->blend = mode; }
bool RageDisplay_Metal::IsZWriteEnabled() const { return m->zWrite; }
bool RageDisplay_Metal::IsZTestEnabled() const { return m->zTest != ZTEST_OFF; }
void RageDisplay_Metal::SetZWrite( bool b ) { m->zWrite = b; }
void RageDisplay_Metal::SetZBias( float f ) { m->zBias = f; }
void RageDisplay_Metal::SetZTestMode( ZTestMode mode ) { m->zTest = mode; }
void RageDisplay_Metal::SetCullMode( CullMode mode ) { m->cull = mode; }
void RageDisplay_Metal::SetAlphaTest( bool b ) { m->alphaTest = b; }

void RageDisplay_Metal::ClearZBuffer()
{
	// Mid-frame depth clear: end this pass and start one that keeps the colour.
	if( m->enc == nil )
		return;
	[m->enc endEncoding];
	[m->enc release];
	m->enc = nil;
	StartPass( m, false, true );
}

void RageDisplay_Metal::SetMaterial( const RageColor &emissive, const RageColor &ambient, const RageColor &diffuse, const RageColor &specular, float shininess )
{
	m->matEmissive = emissive;
	m->matAmbient = ambient;
	m->matDiffuse = diffuse;
	m->matSpecular = specular;
	m->matShininess = shininess;
	// GL with lighting off uses glColor = diffuse + emissive + ambient.
	RageColor c = diffuse;
	c.r += emissive.r + ambient.r;
	c.g += emissive.g + ambient.g;
	c.b += emissive.b + ambient.b;
	m->unlitColor = c;
}

void RageDisplay_Metal::SetLighting( bool b ) { m->lighting = b; }
void RageDisplay_Metal::SetLightOff( int index ) { if( index == 0 ) m->lightOn = false; }

void RageDisplay_Metal::SetLightDirectional( int index, const RageColor &ambient, const RageColor &diffuse, const RageColor &specular, const RageVector3 &dir )
{
	if( index != 0 )
		return;
	m->lightOn = true;
	m->lightAmbient = ambient;
	m->lightDiffuse = diffuse;
	m->lightSpecular = specular;
	m->lightDir = dir;
}

/* ---- screenshots ------------------------------------------------------- */

RageSurface *RageDisplay_Metal::CreateScreenshot()
{
	if( m->colorTarget == nil )
		return NULL;
	if( m->lastCmd )
		[m->lastCmd waitUntilCompleted];
	const int w = m->targetW, h = m->targetH;
	const NSUInteger pitch = (NSUInteger) w * 4;
	RageSurface *surf = NULL;
	@autoreleasepool
	{
		id<MTLBuffer> buf = [[m->device newBufferWithLength:pitch * h options:MTLResourceStorageModeShared] autorelease];
		id<MTLCommandBuffer> c = [m->queue commandBuffer];
		id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
		[b copyFromTexture:m->colorTarget sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
			sourceSize:MTLSizeMake(w, h, 1) toBuffer:buf destinationOffset:0
			destinationBytesPerRow:pitch destinationBytesPerImage:pitch * h];
		[b endEncoding];
		[c commit];
		[c waitUntilCompleted];

		// BGRA bytes; alpha is ignored for screenshots.
		surf = CreateSurface( w, h, 32, 0x00FF0000, 0x0000FF00, 0x000000FF, 0x00000000 );
		const uint8_t *srcBytes = (const uint8_t *) [buf contents];
		for( int y = 0; y < h; ++y )
			memcpy( (uint8_t *) surf->pixels + y * surf->pitch, srcBytes + y * pitch, pitch );
	}
	return surf;
}

/*
 * Rave It Out project, 2026. Released under the same license as the rest of
 * the engine.
 */
