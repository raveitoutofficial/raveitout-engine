#include "global.h"
#include "RageDisplay_GLES3.h"
#include "RageLog.h"
#include "RageMath.h"
#include "RageSurface.h"
#include "RageSurfaceUtils.h"
#include "RageTextureManager.h"
#include "RageTimer.h"
#include "RageUtil.h"
#include "PrefsManager.h"
#include "DisplaySpec.h"
#include "arch/LowLevelWindow/LowLevelWindow_Android.h"

#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>

#include <algorithm>
#include <cstddef>
#include <map>
#include <vector>

/* ------------------------------------------------------------------------ *
 * Shaders (GLSL ES 3.00). A line-for-line port of RageDisplay_Metal's MSL.
 * ------------------------------------------------------------------------ */
static const char *g_sVertexShader = R"GLSL(#version 300 es
precision highp float;

layout(location = 0) in vec3 aPos;
layout(location = 1) in vec3 aNormal;
layout(location = 2) in vec2 aTex;
layout(location = 3) in vec2 aTexMatrixScale;	// per-vertex texture-matrix scale (models)
layout(location = 4) in vec4 aColor;			// normalized from ubytes

uniform mat4 uProj;
uniform mat4 uModelView;
uniform mat4 uTexMatrix;
uniform int uLighting;
uniform int uSphereMap0;
uniform int uSphereMap1;
uniform vec4 uMatEmissive, uMatAmbient, uMatDiffuse, uMatSpecular;
uniform float uMatShininess;
uniform int uLightOn;
uniform vec4 uLightAmbient, uLightDiffuse, uLightSpecular;
uniform vec3 uLightDir;		// eye space, towards the light

out vec4 vColor;
out vec4 vSpec;
out vec2 vUV0;
out vec2 vUV1;

vec2 SphereMapUV( vec3 eyePos, vec3 n )
{
	vec3 u = normalize( eyePos );
	vec3 r = reflect( u, n );
	float m = 2.0 * sqrt( r.x*r.x + r.y*r.y + (r.z+1.0)*(r.z+1.0) );
	return vec2( r.x/m + 0.5, r.y/m + 0.5 );
}

void main()
{
	vec4 eye = uModelView * vec4( aPos, 1.0 );
	gl_Position = uProj * eye;

	vec3 n = normalize( (uModelView * vec4( aNormal, 0.0 )).xyz );
	vSpec = vec4( 0.0 );
	if( uLighting != 0 )
	{
		// GL fixed-function lighting, one directional light, infinite viewer.
		vec4 c = uMatEmissive + uMatAmbient * vec4( 0.2, 0.2, 0.2, 1.0 );
		if( uLightOn != 0 )
		{
			vec3 L = normalize( uLightDir );
			float ndl = max( dot( n, L ), 0.0 );
			c += uMatAmbient * uLightAmbient + uMatDiffuse * uLightDiffuse * ndl;
			if( ndl > 0.0 )
			{
				vec3 H = normalize( L + vec3( 0.0, 0.0, 1.0 ) );
				float s = pow( max( dot( n, H ), 0.0 ), max( uMatShininess, 0.0001 ) );
				vSpec = uMatSpecular * uLightSpecular * s;
			}
		}
		c.a = uMatDiffuse.a;
		vColor = clamp( c, 0.0, 1.0 );
	}
	else
	{
		vColor = aColor;
	}

	vec4 tt = uTexMatrix * vec4( aTex, 0.0, 1.0 );
	vec2 trans = vec2( uTexMatrix[3][0], uTexMatrix[3][1] );
	vec2 uv = tt.xy - trans + trans * aTexMatrixScale;
	vec2 sphere = SphereMapUV( eye.xyz, n );
	vUV0 = uSphereMap0 != 0 ? (uTexMatrix * vec4( sphere, 0.0, 1.0 )).xy : uv;
	vUV1 = uSphereMap1 != 0 ? sphere : uv;
}
)GLSL";

static const char *g_sFragmentShader = R"GLSL(#version 300 es
precision mediump float;

in vec4 vColor;
in vec4 vSpec;
in highp vec2 vUV0;
in highp vec2 vUV1;

uniform sampler2D uTex0;
uniform sampler2D uTex1;
uniform int uTexOn0, uTexOn1;
uniform int uTexMode0, uTexMode1;	// 0 modulate, 1 add, 2 glow
uniform int uAlphaTest;

out vec4 fragColor;

vec4 Combine( vec4 prev, vec4 s, int mode )
{
	if( mode == 1 )			// GL_ADD
		return vec4( prev.rgb + s.rgb, prev.a * s.a );
	if( mode == 2 )			// glow: diffuse colour, alpha = diffuse a * texture a
		return vec4( prev.rgb, prev.a * s.a );
	return prev * s;		// GL_MODULATE
}

void main()
{
	vec4 c = vColor;
	if( uTexOn0 != 0 )
		c = Combine( c, texture( uTex0, vUV0 ), uTexMode0 );
	if( uTexOn1 != 0 )
		c = Combine( c, texture( uTex1, vUV1 ), uTexMode1 );
	c.rgb += vSpec.rgb;	// GL adds specular after texturing (separate specular)
	if( uAlphaTest != 0 && c.a <= 0.01 )
		discard;
	fragColor = clamp( c, 0.0, 1.0 );
}
)GLSL";

/* ------------------------------------------------------------------------ */

namespace
{
	struct GVert
	{
		float p[3];
		float n[3];
		float t[2];
		float tms[2];
		uint8_t c[4];	// r,g,b,a
	};

	struct GTex
	{
		GLuint tex;
		int w, h;		// allocated (power-of-two) size
		bool bLinear;
		bool bWrap;
		bool bMips;
	};

	const int NUM_UNITS = 2;

	/* RGBA8 is what GL_RGBA/GL_UNSIGNED_BYTE reads (bytes R,G,B,A on a
	 * little-endian CPU). The rest are listed so the engine can describe
	 * surfaces; CreateTexture converts everything to RGBA8. */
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

	enum Uniform
	{
		U_PROJ, U_MODELVIEW, U_TEXMATRIX, U_LIGHTING, U_SPHERE0, U_SPHERE1,
		U_MAT_EMISSIVE, U_MAT_AMBIENT, U_MAT_DIFFUSE, U_MAT_SPECULAR, U_MAT_SHININESS,
		U_LIGHT_ON, U_LIGHT_AMBIENT, U_LIGHT_DIFFUSE, U_LIGHT_SPECULAR, U_LIGHT_DIR,
		U_TEX0, U_TEX1, U_TEXON0, U_TEXON1, U_TEXMODE0, U_TEXMODE1, U_ALPHATEST,
		NUM_UNIFORMS
	};
	const char *UNIFORM_NAMES[NUM_UNIFORMS] = {
		"uProj", "uModelView", "uTexMatrix", "uLighting", "uSphereMap0", "uSphereMap1",
		"uMatEmissive", "uMatAmbient", "uMatDiffuse", "uMatSpecular", "uMatShininess",
		"uLightOn", "uLightAmbient", "uLightDiffuse", "uLightSpecular", "uLightDir",
		"uTex0", "uTex1", "uTexOn0", "uTexOn1", "uTexMode0", "uTexMode1", "uAlphaTest",
	};
}

static RageDisplay_GLES3 *g_pGLES3 = NULL;

struct RageDisplay_GLES3::Impl
{
	LowLevelWindow_Android *pWind = NULL;
	GLuint program = 0;
	GLint uniforms[NUM_UNIFORMS] = {};
	GLuint vao = 0, vbo = 0;
	GLuint samplers[2][2][2] = {};	// [linear][wrap][mips]
	GLuint whiteTex = 0;
	float maxAniso = 1.0f;
	int maxTexSize = 4096;
	int viewX = 0, viewY = 0, viewW = 0, viewH = 0;	// the game's area in the window

	// Textures.
	std::map<unsigned, GTex> textures;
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
};

/* ---- compiled geometry (3D models) ------------------------------------- */

class RageCompiledGeometryGLES3: public RageCompiledGeometry
{
public:
	struct Mesh { std::vector<GVert> verts; };
	std::vector<Mesh> m_Meshes;	// already expanded to triangle lists

	void Allocate( const vector<msMesh> &vMeshes ) { m_Meshes.resize( vMeshes.size() ); }
	void Change( const vector<msMesh> &vMeshes )
	{
		m_Meshes.resize( vMeshes.size() );
		for( size_t i = 0; i < vMeshes.size(); ++i )
		{
			const msMesh &mesh = vMeshes[i];
			std::vector<GVert> &out = m_Meshes[i].verts;
			out.clear();
			out.reserve( mesh.Triangles.size() * 3 );
			for( const msTriangle &tri : mesh.Triangles )
			{
				for( int k = 0; k < 3; ++k )
				{
					const RageModelVertex &v = mesh.Vertices[ tri.nVertexIndices[k] ];
					GVert gv;
					gv.p[0] = v.p[0]; gv.p[1] = v.p[1]; gv.p[2] = v.p[2];
					gv.n[0] = v.n[0]; gv.n[1] = v.n[1]; gv.n[2] = v.n[2];
					gv.t[0] = v.t[0]; gv.t[1] = v.t[1];
					gv.tms[0] = v.TextureMatrixScale.x; gv.tms[1] = v.TextureMatrixScale.y;
					gv.c[0] = gv.c[1] = gv.c[2] = gv.c[3] = 255;
					out.push_back( gv );
				}
			}
		}
	}
	void Draw( int iMeshIndex ) const
	{
		const std::vector<GVert> &v = m_Meshes[iMeshIndex].verts;
		if( !v.empty() )
			g_pGLES3->DrawModelTriangles( &v[0], (int) v.size() );
	}
};

/* ------------------------------------------------------------------------ */

RageDisplay_GLES3::RageDisplay_GLES3(): m( new Impl )
{
	g_pGLES3 = this;
}

RageDisplay_GLES3::~RageDisplay_GLES3()
{
	for( auto &t : m->textures )
		glDeleteTextures( 1, &t.second.tex );
	if( m->whiteTex ) glDeleteTextures( 1, &m->whiteTex );
	for( int a = 0; a < 2; ++a ) for( int b = 0; b < 2; ++b ) for( int c = 0; c < 2; ++c )
		if( m->samplers[a][b][c] ) glDeleteSamplers( 1, &m->samplers[a][b][c] );
	if( m->vbo ) glDeleteBuffers( 1, &m->vbo );
	if( m->vao ) glDeleteVertexArrays( 1, &m->vao );
	if( m->program ) glDeleteProgram( m->program );
	delete m->pWind;
	delete m;
	g_pGLES3 = NULL;
}

static GLuint CompileShader( GLenum type, const char *src, RString &sError )
{
	GLuint s = glCreateShader( type );
	glShaderSource( s, 1, &src, NULL );
	glCompileShader( s );
	GLint ok = 0;
	glGetShaderiv( s, GL_COMPILE_STATUS, &ok );
	if( !ok )
	{
		char log[2048] = "";
		glGetShaderInfoLog( s, sizeof(log), NULL, log );
		sError = ssprintf( "%s shader failed to compile: %s", type == GL_VERTEX_SHADER ? "Vertex" : "Fragment", log );
		glDeleteShader( s );
		return 0;
	}
	return s;
}

RString RageDisplay_GLES3::Init( const VideoModeParams &p, bool bAllowUnacceleratedRenderer )
{
	m->pWind = new LowLevelWindow_Android;

	// The window class creates the EGL context; it has to exist before any GL call.
	bool bIgnore = false;
	RString sError = SetVideoMode( p, bIgnore );
	if( sError != "" )
		return sError;

	GLuint vs = CompileShader( GL_VERTEX_SHADER, g_sVertexShader, sError );
	if( !vs ) return sError;
	GLuint fs = CompileShader( GL_FRAGMENT_SHADER, g_sFragmentShader, sError );
	if( !fs ) { glDeleteShader( vs ); return sError; }
	m->program = glCreateProgram();
	glAttachShader( m->program, vs );
	glAttachShader( m->program, fs );
	glLinkProgram( m->program );
	glDeleteShader( vs );
	glDeleteShader( fs );
	GLint ok = 0;
	glGetProgramiv( m->program, GL_LINK_STATUS, &ok );
	if( !ok )
	{
		char log[2048] = "";
		glGetProgramInfoLog( m->program, sizeof(log), NULL, log );
		return ssprintf( "GLES3 shaders failed to link: %s", log );
	}
	glUseProgram( m->program );
	for( int i = 0; i < NUM_UNIFORMS; ++i )
		m->uniforms[i] = glGetUniformLocation( m->program, UNIFORM_NAMES[i] );
	glUniform1i( m->uniforms[U_TEX0], 0 );
	glUniform1i( m->uniforms[U_TEX1], 1 );

	// One streaming vertex buffer, re-filled (orphaned) for every draw.
	glGenVertexArrays( 1, &m->vao );
	glBindVertexArray( m->vao );
	glGenBuffers( 1, &m->vbo );
	glBindBuffer( GL_ARRAY_BUFFER, m->vbo );
	const GLsizei stride = sizeof(GVert);
	glEnableVertexAttribArray( 0 );
	glVertexAttribPointer( 0, 3, GL_FLOAT, GL_FALSE, stride, (void *) offsetof(GVert, p) );
	glEnableVertexAttribArray( 1 );
	glVertexAttribPointer( 1, 3, GL_FLOAT, GL_FALSE, stride, (void *) offsetof(GVert, n) );
	glEnableVertexAttribArray( 2 );
	glVertexAttribPointer( 2, 2, GL_FLOAT, GL_FALSE, stride, (void *) offsetof(GVert, t) );
	glEnableVertexAttribArray( 3 );
	glVertexAttribPointer( 3, 2, GL_FLOAT, GL_FALSE, stride, (void *) offsetof(GVert, tms) );
	glEnableVertexAttribArray( 4 );
	glVertexAttribPointer( 4, 4, GL_UNSIGNED_BYTE, GL_TRUE, stride, (void *) offsetof(GVert, c) );

	const char *ext = (const char *) glGetString( GL_EXTENSIONS );
	if( ext && strstr( ext, "GL_EXT_texture_filter_anisotropic" ) )
	{
		glGetFloatv( GL_MAX_TEXTURE_MAX_ANISOTROPY_EXT, &m->maxAniso );
		m->maxAniso = std::min( m->maxAniso, 8.0f );
	}
	glGetIntegerv( GL_MAX_TEXTURE_SIZE, &m->maxTexSize );

	for( int lin = 0; lin < 2; ++lin ) for( int wrap = 0; wrap < 2; ++wrap ) for( int mips = 0; mips < 2; ++mips )
	{
		GLuint s;
		glGenSamplers( 1, &s );
		glSamplerParameteri( s, GL_TEXTURE_MAG_FILTER, lin ? GL_LINEAR : GL_NEAREST );
		glSamplerParameteri( s, GL_TEXTURE_MIN_FILTER, mips
			? (lin ? GL_LINEAR_MIPMAP_LINEAR : GL_NEAREST_MIPMAP_NEAREST)
			: (lin ? GL_LINEAR : GL_NEAREST) );
		const GLint wm = wrap ? GL_REPEAT : GL_CLAMP_TO_EDGE;
		glSamplerParameteri( s, GL_TEXTURE_WRAP_S, wm );
		glSamplerParameteri( s, GL_TEXTURE_WRAP_T, wm );
		// Mipmapped images (e.g. wheel jackets) get anisotropic filtering so
		// they stay sharp and don't shimmer when turned at an angle.
		if( lin && mips && m->maxAniso > 1.0f )
			glSamplerParameterf( s, GL_TEXTURE_MAX_ANISOTROPY_EXT, m->maxAniso );
		m->samplers[lin][wrap][mips] = s;
	}

	glGenTextures( 1, &m->whiteTex );
	glBindTexture( GL_TEXTURE_2D, m->whiteTex );
	const uint8_t white[4] = { 255, 255, 255, 255 };
	glTexImage2D( GL_TEXTURE_2D, 0, GL_RGBA8, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE, white );

	glFrontFace( GL_CCW );
	glPixelStorei( GL_UNPACK_ALIGNMENT, 1 );

	LOG->Info( "GLES3: %s / %s / %s; max texture %d, anisotropy %.0fx",
		(const char *) glGetString(GL_VENDOR), (const char *) glGetString(GL_RENDERER),
		(const char *) glGetString(GL_VERSION), m->maxTexSize, m->maxAniso );
	const GLenum err = glGetError();
	if( err != GL_NO_ERROR )
		LOG->Warn( "GLES3: GL error 0x%x after setup", err );
	return RString();
}

RString RageDisplay_GLES3::TryVideoMode( const VideoModeParams &p, bool &bNewDeviceOut )
{
	RString err = m->pWind->TryVideoMode( p, bNewDeviceOut );
	if( err != "" )
		return err;
	// The EGL context lives as long as the game: textures stay valid.
	bNewDeviceOut = false;
	ResolutionChanged();
	return RString();
}

void RageDisplay_GLES3::GetDisplaySpecs( DisplaySpecs &out ) const
{
	m->pWind->GetDisplaySpecs( out );
}

ActualVideoModeParams RageDisplay_GLES3::GetActualVideoModeParams() const
{
	return m->pWind->GetActualVideoModeParams();
}

const RageDisplay::RagePixelFormatDesc *RageDisplay_GLES3::GetPixelFormatDesc( RagePixelFormat pf ) const
{
	ASSERT( pf >= 0 && pf < NUM_RagePixelFormat );
	return &PIXEL_FORMAT_DESC[pf];
}

bool RageDisplay_GLES3::SupportsTextureFormat( RagePixelFormat pixfmt, bool realtime )
{
	return pixfmt == RagePixelFormat_RGBA8;
}

int RageDisplay_GLES3::GetMaxTextureSize() const { return m->maxTexSize; }
/* As RageDisplay_Metal / RageDisplay_OGL: models then draw their additive
 * layer (e.g. a sphere-mapped shine) as a separate BLEND_ADD pass. */
int RageDisplay_GLES3::GetNumTextureUnits() { return 1; }

/* ---- frame ------------------------------------------------------------- */

bool RageDisplay_GLES3::BeginFrame()
{
	// The surface size is re-read every frame (rotation lands a frame late).
	int w = 0, h = 0;
	if( !m->pWind->GetSurfaceSize( w, h ) )
	{
		const ActualVideoModeParams p = m->pWind->GetActualVideoModeParams();
		w = p.windowWidth; h = p.windowHeight;
	}
	// Clear the whole window, then draw the game into its 16:9 area (the
	// theme only knows 4:3..16:9; the rest of a 20:9 phone is for touch pads).
	glDisable( GL_SCISSOR_TEST );
	glViewport( 0, 0, w, h );
	glClearColor( 0, 0, 0, 1 );
	glClearDepthf( 1.0f );
	glDepthMask( GL_TRUE );
	glClear( GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT );
	int gx, gy, gw, gh;
	LowLevelWindow_Android::GameRect( w, h, gx, gy, gw, gh );
	m->viewX = gx; m->viewY = gy; m->viewW = gw; m->viewH = gh;
	glViewport( gx, gy, gw, gh );
	return RageDisplay::BeginFrame();
}

void RageDisplay_GLES3::EndFrame()
{
	// Work time for the FPS/timing log, measured before any waiting.
	static RageTimer s_AfterSwap;
	RageDisplay::NoteFrameWork( s_AfterSwap.PeekDeltaTime(), GetActualVideoModeParams().rate );

	FrameLimitBeforeVsync( GetActualVideoModeParams().rate );
	m->pWind->SwapBuffers();	// vsync'd; also waits here while the app is paused
	FrameLimitAfterVsync();
	s_AfterSwap.Touch();

	m->pWind->Update();
	RageDisplay::EndFrame();
}

/* ---- drawing ----------------------------------------------------------- */

static void ApplyBlend( BlendMode mode )
{
	GLenum op = GL_FUNC_ADD;
	if( mode == BLEND_INVERT_DEST ) op = GL_FUNC_SUBTRACT;
	else if( mode == BLEND_SUBTRACT ) op = GL_FUNC_REVERSE_SUBTRACT;
	glBlendEquation( op );

	GLenum sRGB, dRGB, sA = GL_ONE, dA = GL_ONE_MINUS_SRC_ALPHA;
	switch( mode )
	{
	case BLEND_NORMAL:		sRGB = GL_SRC_ALPHA; dRGB = GL_ONE_MINUS_SRC_ALPHA; break;
	case BLEND_ADD:			sRGB = GL_SRC_ALPHA; dRGB = GL_ONE; break;
	case BLEND_SUBTRACT:	sRGB = GL_SRC_ALPHA; dRGB = GL_ONE_MINUS_SRC_ALPHA; break;
	case BLEND_MODULATE:	sRGB = GL_ZERO; dRGB = GL_SRC_COLOR; break;
	case BLEND_COPY_SRC:	sRGB = GL_ONE; dRGB = GL_ZERO; sA = GL_ONE; dA = GL_ZERO; break;
	case BLEND_ALPHA_MASK:	sRGB = GL_ZERO; dRGB = GL_ONE; sA = GL_ZERO; dA = GL_SRC_ALPHA; break;
	case BLEND_ALPHA_KNOCK_OUT: sRGB = GL_ZERO; dRGB = GL_ONE; sA = GL_ZERO; dA = GL_ONE_MINUS_SRC_ALPHA; break;
	case BLEND_ALPHA_MULTIPLY: sRGB = GL_SRC_ALPHA; dRGB = GL_ZERO; break;
	case BLEND_WEIGHTED_MULTIPLY: sRGB = GL_DST_COLOR; dRGB = GL_SRC_COLOR; break;
	case BLEND_INVERT_DEST:	sRGB = GL_ONE; dRGB = GL_ONE; break;
	case BLEND_NO_EFFECT:	sRGB = GL_ZERO; dRGB = GL_ONE; sA = GL_ZERO; dA = GL_ONE; break;
	default:				sRGB = GL_SRC_ALPHA; dRGB = GL_ONE_MINUS_SRC_ALPHA; break;
	}
	glEnable( GL_BLEND );
	glBlendFuncSeparate( sRGB, dRGB, sA, dA );
}

static void Color4( GLint loc, const RageColor &c ) { glUniform4f( loc, c.r, c.g, c.b, c.a ); }

void RageDisplay_GLES3::DrawModelTriangles( const void *pVerts, int iNumVerts )
{
	if( iNumVerts <= 0 )
		return;
	const GLint *u = m->uniforms;

	glBindVertexArray( m->vao );
	glBindBuffer( GL_ARRAY_BUFFER, m->vbo );
	glBufferData( GL_ARRAY_BUFFER, (GLsizeiptr) iNumVerts * sizeof(GVert), pVerts, GL_STREAM_DRAW );

	RageMatrix proj, mv;
	RageMatrixMultiply( &proj, GetCentering(), GetProjectionTop() );
	RageMatrixMultiply( &mv, GetViewTop(), GetWorldTop() );
	glUniformMatrix4fv( u[U_PROJ], 1, GL_FALSE, &proj.m[0][0] );
	glUniformMatrix4fv( u[U_MODELVIEW], 1, GL_FALSE, &mv.m[0][0] );
	glUniformMatrix4fv( u[U_TEXMATRIX], 1, GL_FALSE, &GetTextureTop()->m[0][0] );
	glUniform1i( u[U_LIGHTING], m->lighting ? 1 : 0 );
	glUniform1i( u[U_SPHERE0], m->sphere[0] ? 1 : 0 );
	glUniform1i( u[U_SPHERE1], m->sphere[1] ? 1 : 0 );
	if( m->lighting )
	{
		Color4( u[U_MAT_EMISSIVE], m->matEmissive );
		Color4( u[U_MAT_AMBIENT], m->matAmbient );
		Color4( u[U_MAT_DIFFUSE], m->matDiffuse );
		Color4( u[U_MAT_SPECULAR], m->matSpecular );
		glUniform1f( u[U_MAT_SHININESS], m->matShininess );
		glUniform1i( u[U_LIGHT_ON], m->lightOn ? 1 : 0 );
		Color4( u[U_LIGHT_AMBIENT], m->lightAmbient );
		Color4( u[U_LIGHT_DIFFUSE], m->lightDiffuse );
		Color4( u[U_LIGHT_SPECULAR], m->lightSpecular );
		glUniform3f( u[U_LIGHT_DIR], m->lightDir.x, m->lightDir.y, m->lightDir.z );
	}

	for( int t = 0; t < NUM_UNITS; ++t )
	{
		GLuint tex = m->whiteTex;
		GLuint smp = m->samplers[0][0][0];
		auto it = m->textures.find( m->bound[t] );
		const bool bOn = m->bound[t] != 0 && it != m->textures.end();
		if( bOn )
		{
			tex = it->second.tex;
			smp = m->samplers[it->second.bLinear][it->second.bWrap][it->second.bMips];
		}
		const int mode = m->texMode[t] == TextureMode_Add ? 1 : (m->texMode[t] == TextureMode_Glow ? 2 : 0);
		glUniform1i( u[t == 0 ? U_TEXON0 : U_TEXON1], bOn ? 1 : 0 );
		glUniform1i( u[t == 0 ? U_TEXMODE0 : U_TEXMODE1], mode );
		glActiveTexture( GL_TEXTURE0 + t );
		glBindTexture( GL_TEXTURE_2D, tex );
		glBindSampler( t, smp );
	}
	glUniform1i( u[U_ALPHATEST], m->alphaTest ? 1 : 0 );

	ApplyBlend( m->blend );

	// GL semantics: with the depth test off, nothing is written either.
	if( m->zTest == ZTEST_OFF )
		glDisable( GL_DEPTH_TEST );
	else
	{
		glEnable( GL_DEPTH_TEST );
		glDepthFunc( m->zTest == ZTEST_WRITE_ON_FAIL ? GL_GREATER : GL_LEQUAL );
		glDepthMask( m->zWrite ? GL_TRUE : GL_FALSE );
	}
	glDepthRangef( 0.05f * m->zBias, 1.0f );

	if( m->cull == CULL_NONE )
		glDisable( GL_CULL_FACE );
	else
	{
		glEnable( GL_CULL_FACE );
		glCullFace( m->cull == CULL_BACK ? GL_BACK : GL_FRONT );
	}

	glDrawArrays( GL_TRIANGLES, 0, iNumVerts );
	// No StatsAddVerts here: RageDisplay's Draw* wrappers already count.
}

static void ToGVert( const RageSpriteVertex &v, GVert &o )
{
	o.p[0] = v.p.x; o.p[1] = v.p.y; o.p[2] = v.p.z;
	o.n[0] = v.n.x; o.n[1] = v.n.y; o.n[2] = v.n.z;
	o.t[0] = v.t.x; o.t[1] = v.t.y;
	o.tms[0] = 1; o.tms[1] = 1;
	o.c[0] = v.c.r; o.c[1] = v.c.g; o.c[2] = v.c.b; o.c[3] = v.c.a;
}

/* Sprite draws use vertex colours, never the model lighting path. */
static std::vector<GVert> g_Scratch;

static void Emit( const RageSpriteVertex v[], const int *idx, int n )
{
	for( int i = 0; i < n; ++i )
	{
		GVert gv;
		ToGVert( v[idx[i]], gv );
		g_Scratch.push_back( gv );
	}
}

#define FLUSH_SPRITES() do { \
	const bool bLit = m->lighting; m->lighting = false; \
	if( !g_Scratch.empty() ) DrawModelTriangles( &g_Scratch[0], (int) g_Scratch.size() ); \
	m->lighting = bLit; } while(0)

void RageDisplay_GLES3::DrawQuadsInternal( const RageSpriteVertex v[], int iNumVerts )
{
	g_Scratch.clear();
	for( int i = 0; i + 3 < iNumVerts; i += 4 )
	{
		const int idx[6] = { i, i+1, i+2, i, i+2, i+3 };
		Emit( v, idx, 6 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_GLES3::DrawQuadStripInternal( const RageSpriteVertex v[], int iNumVerts )
{
	g_Scratch.clear();
	for( int i = 0; i + 3 < iNumVerts; i += 2 )
	{
		const int idx[6] = { i, i+1, i+2, i+1, i+3, i+2 };
		Emit( v, idx, 6 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_GLES3::DrawSymmetricQuadStripInternal( const RageSpriteVertex v[], int iNumVerts )
{
	// Rows of 3 (left, middle, right); each pair of rows is 4 triangles meeting
	// at the middle column (same order as RageDisplay_OGL).
	g_Scratch.clear();
	for( int i = 0; i + 5 < iNumVerts; i += 3 )
	{
		const int idx[12] = { i+1, i+3, i, i+1, i+4, i+3, i+1, i+5, i+4, i+1, i+2, i+5 };
		Emit( v, idx, 12 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_GLES3::DrawFanInternal( const RageSpriteVertex v[], int iNumVerts )
{
	g_Scratch.clear();
	for( int i = 1; i + 1 < iNumVerts; ++i )
	{
		const int idx[3] = { 0, i, i+1 };
		Emit( v, idx, 3 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_GLES3::DrawStripInternal( const RageSpriteVertex v[], int iNumVerts )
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

void RageDisplay_GLES3::DrawTrianglesInternal( const RageSpriteVertex v[], int iNumVerts )
{
	g_Scratch.clear();
	for( int i = 0; i + 2 < iNumVerts; i += 3 )
	{
		const int idx[3] = { i, i+1, i+2 };
		Emit( v, idx, 3 );
	}
	FLUSH_SPRITES();
}

void RageDisplay_GLES3::DrawCompiledGeometryInternal( const RageCompiledGeometry *p, int iMeshIndex )
{
	// Unlit models take their colour from SetMaterial (as GL's glColor): feed
	// it through the lighting path with only an emissive term.
	const RageColor saved = m->matDiffuse;
	const bool bLit = m->lighting;
	if( !bLit )
	{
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

RageCompiledGeometry *RageDisplay_GLES3::CreateCompiledGeometry() { return new RageCompiledGeometryGLES3; }
void RageDisplay_GLES3::DeleteCompiledGeometry( RageCompiledGeometry *p ) { delete p; }

/* ---- textures ---------------------------------------------------------- */

/* The engine doesn't always hand us pixels in the format it names (e.g.
 * RageBitmapTexture passes 24-bit images untouched with pixfmt RGBA8), so
 * look at the surface's real layout and convert to RGBA8 when it differs. */
static RageSurface *ToRGBA8( RageSurface *img, bool &bOwned )
{
	const RageDisplay::RagePixelFormatDesc &d = PIXEL_FORMAT_DESC[RagePixelFormat_RGBA8];
	bOwned = false;
	if( img->format->BitsPerPixel == d.bpp &&
	    img->format->Mask[0] == d.masks[0] && img->format->Mask[1] == d.masks[1] &&
	    img->format->Mask[2] == d.masks[2] && img->format->Mask[3] == d.masks[3] )
		return img;
	RageSurface *out = NULL;
	RageSurfaceUtils::ConvertSurface( img, out, img->w, img->h, d.bpp, d.masks[0], d.masks[1], d.masks[2], d.masks[3] );
	bOwned = true;
	return out;
}

static void Upload( RageSurface *src, int x, int y, int w, int h )
{
	glPixelStorei( GL_UNPACK_ROW_LENGTH, src->pitch / 4 );
	glTexSubImage2D( GL_TEXTURE_2D, 0, x, y, w, h, GL_RGBA, GL_UNSIGNED_BYTE, src->pixels );
	glPixelStorei( GL_UNPACK_ROW_LENGTH, 0 );
}

unsigned RageDisplay_GLES3::CreateTexture( RagePixelFormat pixfmt, RageSurface *img, bool bGenerateMipMaps )
{
	bool bOwned;
	RageSurface *src = ToRGBA8( img, bOwned );

	/* Like RageDisplay_OGL: the texture is rounded up to power-of-two sizes and
	 * the image goes in its top-left corner; callers rely on that. */
	GTex t;
	t.w = power_of_two( src->w );
	t.h = power_of_two( src->h );
	glGenTextures( 1, &t.tex );
	glActiveTexture( GL_TEXTURE0 );
	glBindTexture( GL_TEXTURE_2D, t.tex );
	glTexImage2D( GL_TEXTURE_2D, 0, GL_RGBA8, t.w, t.h, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL );
	Upload( src, 0, 0, src->w, src->h );
	if( bOwned )
		delete src;

	t.bMips = bGenerateMipMaps && (t.w > 1 || t.h > 1);
	if( t.bMips )
		glGenerateMipmap( GL_TEXTURE_2D );
	t.bLinear = true;
	t.bWrap = false;

	const unsigned h = m->nextTex++;
	m->textures[h] = t;
	return h;
}

void RageDisplay_GLES3::UpdateTexture( unsigned iTexHandle, RageSurface *img, int xoffset, int yoffset, int width, int height )
{
	auto it = m->textures.find( iTexHandle );
	if( it == m->textures.end() )
		return;
	bool bOwned;
	RageSurface *src = ToRGBA8( img, bOwned );
	glActiveTexture( GL_TEXTURE0 );
	glBindTexture( GL_TEXTURE_2D, it->second.tex );
	Upload( src, xoffset, yoffset, width, height );
	if( it->second.bMips )
		glGenerateMipmap( GL_TEXTURE_2D );
	if( bOwned )
		delete src;
}

void RageDisplay_GLES3::DeleteTexture( unsigned iTexHandle )
{
	auto it = m->textures.find( iTexHandle );
	if( it == m->textures.end() )
		return;
	// GL keeps the texture alive until queued draws that use it are done.
	glDeleteTextures( 1, &it->second.tex );
	m->textures.erase( it );
	for( int u = 0; u < NUM_UNITS; ++u )
		if( m->bound[u] == iTexHandle ) m->bound[u] = 0;
}

void RageDisplay_GLES3::ClearAllTextures()
{
	// Unbind only; texture modes and sphere mapping are left alone (as OGL).
	for( int u = 0; u < NUM_UNITS; ++u )
		m->bound[u] = 0;
}

void RageDisplay_GLES3::SetTexture( TextureUnit tu, unsigned iTexture )
{
	if( tu < NUM_UNITS ) m->bound[tu] = iTexture;
}

void RageDisplay_GLES3::SetTextureMode( TextureUnit tu, TextureMode tm )
{
	if( tu < NUM_UNITS ) m->texMode[tu] = tm;
}

void RageDisplay_GLES3::SetTextureWrapping( TextureUnit tu, bool b )
{
	if( tu >= NUM_UNITS ) return;
	auto it = m->textures.find( m->bound[tu] );
	if( it != m->textures.end() ) it->second.bWrap = b;
}

void RageDisplay_GLES3::SetTextureFiltering( TextureUnit tu, bool b )
{
	if( tu >= NUM_UNITS ) return;
	auto it = m->textures.find( m->bound[tu] );
	if( it != m->textures.end() ) it->second.bLinear = b;
}

void RageDisplay_GLES3::SetSphereEnvironmentMapping( TextureUnit tu, bool b )
{
	if( tu < NUM_UNITS ) m->sphere[tu] = b;
}

void RageDisplay_GLES3::SetCelShaded( int stage ) { /* later, with Metal's Phase 2 */ }

/* ---- render state ------------------------------------------------------ */

void RageDisplay_GLES3::SetBlendMode( BlendMode mode ) { if( mode >= 0 && mode < NUM_BlendMode ) m->blend = mode; }
bool RageDisplay_GLES3::IsZWriteEnabled() const { return m->zWrite; }
bool RageDisplay_GLES3::IsZTestEnabled() const { return m->zTest != ZTEST_OFF; }
void RageDisplay_GLES3::SetZWrite( bool b ) { m->zWrite = b; }
void RageDisplay_GLES3::SetZBias( float f ) { m->zBias = f; }
void RageDisplay_GLES3::SetZTestMode( ZTestMode mode ) { m->zTest = mode; }
void RageDisplay_GLES3::SetCullMode( CullMode mode ) { m->cull = mode; }
void RageDisplay_GLES3::SetAlphaTest( bool b ) { m->alphaTest = b; }

void RageDisplay_GLES3::ClearZBuffer()
{
	glDepthMask( GL_TRUE );
	glClear( GL_DEPTH_BUFFER_BIT );
}

void RageDisplay_GLES3::SetMaterial( const RageColor &emissive, const RageColor &ambient, const RageColor &diffuse, const RageColor &specular, float shininess )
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

void RageDisplay_GLES3::SetLighting( bool b ) { m->lighting = b; }
void RageDisplay_GLES3::SetLightOff( int index ) { if( index == 0 ) m->lightOn = false; }

void RageDisplay_GLES3::SetLightDirectional( int index, const RageColor &ambient, const RageColor &diffuse, const RageColor &specular, const RageVector3 &dir )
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

RageSurface *RageDisplay_GLES3::CreateScreenshot()
{
	const int w = m->viewW, h = m->viewH;
	if( w <= 0 || h <= 0 )
		return NULL;
	std::vector<uint8_t> buf( (size_t) w * h * 4 );
	glPixelStorei( GL_PACK_ALIGNMENT, 1 );
	glReadPixels( m->viewX, m->viewY, w, h, GL_RGBA, GL_UNSIGNED_BYTE, &buf[0] );
	// Bytes R,G,B,A; GL rows go bottom-up. Alpha is ignored for screenshots.
	RageSurface *surf = CreateSurface( w, h, 32, 0x000000FF, 0x0000FF00, 0x00FF0000, 0x00000000 );
	for( int y = 0; y < h; ++y )
		memcpy( (uint8_t *) surf->pixels + y * surf->pitch, &buf[(size_t)(h - 1 - y) * w * 4], (size_t) w * 4 );
	return surf;
}

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
