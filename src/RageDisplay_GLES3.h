/* RageDisplay_GLES3 - OpenGL ES 3 renderer for Android (android-port branch).
 *
 * Modeled on RageDisplay_Metal: no fixed-function pipeline, one shader pair
 * that reproduces what the engine expects from classic OpenGL (projection /
 * modelview / texture matrices, vertex colour, two texture units with
 * modulate / add / glow, alpha test, one directional light with GL-style
 * materials, sphere-map texture generation). Draws straight into the window
 * (LowLevelWindow_Android owns EGL).
 */

#ifndef RAGE_DISPLAY_GLES3_H
#define RAGE_DISPLAY_GLES3_H

#include "RageDisplay.h"

class RageDisplay_GLES3: public RageDisplay
{
public:
	RageDisplay_GLES3();
	virtual ~RageDisplay_GLES3();
	virtual RString Init( const VideoModeParams &p, bool bAllowUnacceleratedRenderer );

	virtual RString GetApiDescription() const { return "OpenGL ES 3"; }
	virtual void GetDisplaySpecs( DisplaySpecs &out ) const;
	const RagePixelFormatDesc *GetPixelFormatDesc( RagePixelFormat pf ) const;

	bool BeginFrame();
	void EndFrame();
	ActualVideoModeParams GetActualVideoModeParams() const;
	void SetBlendMode( BlendMode mode );
	bool SupportsTextureFormat( RagePixelFormat pixfmt, bool realtime=false );
	bool SupportsPerVertexMatrixScale() { return true; }
	unsigned CreateTexture( RagePixelFormat pixfmt, RageSurface* img, bool bGenerateMipMaps );
	void UpdateTexture( unsigned iTexHandle, RageSurface* img, int xoffset, int yoffset, int width, int height );
	void DeleteTexture( unsigned iTexHandle );
	void ClearAllTextures();
	int GetNumTextureUnits();
	void SetTexture( TextureUnit tu, unsigned iTexture );
	void SetTextureMode( TextureUnit tu, TextureMode tm );
	void SetTextureWrapping( TextureUnit tu, bool b );
	int GetMaxTextureSize() const;
	void SetTextureFiltering( TextureUnit tu, bool b );
	bool IsZWriteEnabled() const;
	bool IsZTestEnabled() const;
	void SetZWrite( bool b );
	void SetZBias( float f );
	void SetZTestMode( ZTestMode mode );
	void ClearZBuffer();
	void SetCullMode( CullMode mode );
	void SetAlphaTest( bool b );
	void SetMaterial(
		const RageColor &emissive,
		const RageColor &ambient,
		const RageColor &diffuse,
		const RageColor &specular,
		float shininess
		);
	void SetLighting( bool b );
	void SetLightOff( int index );
	void SetLightDirectional(
		int index,
		const RageColor &ambient,
		const RageColor &diffuse,
		const RageColor &specular,
		const RageVector3 &dir );

	void SetSphereEnvironmentMapping( TextureUnit tu, bool b );
	void SetCelShaded( int stage );

	RageCompiledGeometry* CreateCompiledGeometry();
	void DeleteCompiledGeometry( RageCompiledGeometry* p );

	RageSurface* CreateScreenshot();

	// Used by the compiled-geometry class.
	void DrawModelTriangles( const void *pVerts, int iNumVerts );

protected:
	void DrawQuadsInternal( const RageSpriteVertex v[], int iNumVerts );
	void DrawQuadStripInternal( const RageSpriteVertex v[], int iNumVerts );
	void DrawFanInternal( const RageSpriteVertex v[], int iNumVerts );
	void DrawStripInternal( const RageSpriteVertex v[], int iNumVerts );
	void DrawTrianglesInternal( const RageSpriteVertex v[], int iNumVerts );
	void DrawCompiledGeometryInternal( const RageCompiledGeometry *p, int iMeshIndex );
	void DrawSymmetricQuadStripInternal( const RageSpriteVertex v[], int iNumVerts );

	RString TryVideoMode( const VideoModeParams &p, bool &bNewDeviceOut );

public:
	struct Impl;	// internal state (RageDisplay_GLES3.cpp)
private:
	Impl *m;
};

#endif

/*
 * (c) 2026 Rave It Out contributors. Unlicense (public domain).
 */
