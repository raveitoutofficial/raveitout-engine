/* RageDisplay_Metal - native Metal renderer for macOS.
 *
 * Opt-in: VideoRenderers=metal,opengl (falls back to OpenGL if Metal can't
 * start). See ~/Developer/RaveItOut/METAL-PLAN.md for the plan and status.
 *
 * Every frame is drawn into an offscreen texture and copied to the window's
 * CAMetalLayer at the end of the frame, which also makes screenshots and
 * resizing simple. Shaders are compiled from source at startup, so building
 * needs nothing beyond Apple's Command Line Tools.
 */

#ifndef RAGE_DISPLAY_METAL_H
#define RAGE_DISPLAY_METAL_H

#include "RageDisplay.h"

class RageDisplay_Metal: public RageDisplay
{
public:
	RageDisplay_Metal();
	virtual ~RageDisplay_Metal();
	virtual RString Init( const VideoModeParams &p, bool bAllowUnacceleratedRenderer );

	virtual RString GetApiDescription() const { return "Metal"; }
	virtual void GetDisplaySpecs( DisplaySpecs &out ) const;
	void ResolutionChanged();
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
	struct Impl;	// internal state (RageDisplay_Metal.mm)
private:
	Impl *m;
};

#endif

/*
 * Rave It Out project, 2026. Released under the same license as the rest of
 * the engine.
 */
