#pragma once

#include "RendererInterface.h"
#include "SceneViewExtension.h"

class FFumenGeometry;
struct FFumenSceneData;

/**
 * Fumen for Unreal. Static meshes are voxelized around the camera (three nested windows) and every voxel face keeps the
 * light it sends on, relit a fixed budget at a time, so light bounces many times. Screen rays and rays through those
 * voxels light the picture and its reflections before post-processing.
 * Settings are r.Fumen.* console variables. Requires deferred shading without Substrate.
 */
class FFumenViewExtension : public FSceneViewExtensionBase
{
public:
	FFumenViewExtension(const FAutoRegister& AutoRegister);
	virtual ~FFumenViewExtension();

	/** Frees the cached textures. Call before the last reference goes: they may only be freed on the render thread. */
	void ReleaseHistories();

	virtual void SetupViewFamily(FSceneViewFamily& InViewFamily) override {}
	virtual void SetupView(FSceneViewFamily& InViewFamily, FSceneView& InView) override {}
	virtual void BeginRenderViewFamily(FSceneViewFamily& InViewFamily) override;
	virtual void PreRenderViewFamily_RenderThread(FRDGBuilder& GraphBuilder, FSceneViewFamily& InViewFamily) override;
	virtual void PostRenderBasePassDeferred_RenderThread(FRDGBuilder& GraphBuilder, FSceneView& InView, const FRenderTargetBindingSlots& RenderTargets,
		TRDGUniformBufferRef<FSceneTextureUniformParameters> SceneTextures) override;
	virtual void PrePostProcessPass_RenderThread(FRDGBuilder& GraphBuilder, const FSceneView& View, const FPostProcessingInputs& Inputs) override;

protected:
	virtual bool IsActiveThisFrame_Internal(const FSceneViewExtensionContext& Context) const override;

private:
	static constexpr int32 Cascades = 3; // FUMEN_CASCADES

	struct FScreenHistory
	{
		TRefCountPtr<IPooledRenderTarget> Color, Info; // accumulated light; view depth and frames averaged
	};

	/** Everything one view remembers between frames. */
	struct FViewHistory
	{
		TRefCountPtr<IPooledRenderTarget> Faces, Radiance, Indirect, Distance, Cone[2];
		TRefCountPtr<FRDGPooledBuffer> FaceList, FaceCount;
		FScreenHistory GI, Reflection;
		TRefCountPtr<IPooledRenderTarget> Lit;
		FIntVector Origin[Cascades];
		float Size[Cascades] = {};
		int32 Version[Cascades] = { -1, -1, -1 };
		int32 Resolution = 0, NextCascade = 0;
		bool bConesReady = false;
		float PreExposure = 1.f;
		FMatrix ViewProjection = FMatrix::Identity;
		TWeakPtr<FFumenSceneData, ESPMode::ThreadSafe> Scene;

		// Frames since something changed. The longer nothing does, the more frames are averaged.
		TArray<FVector4f> Lights;
		FVector4f Sun[3]; // direction, color, sky color
		int32 StillLight = 0, StillScene = 0, StillView = 0, SeenVersion = -1;
		uint32 LastFrame = 0;

		bool IsWorldReady() const { return Version[0] >= 0 && Version[1] >= 0 && Version[2] >= 0; }
		// 0 while light is changing, 1 once nothing has changed for a while. A moving object only changes the light
		// near it, so it holds the average low instead of making the whole picture flicker.
		float Settled() const
		{
			return FMath::Min(FMath::Clamp((StillLight - 90) / 120.f, 0.f, 1.f), FMath::Clamp(0.2f + (StillScene - 180) / 120.f, 0.2f, 1.f));
		}
	};

	struct FFrame; // what every pass of one view shares

	bool CanRender(const FSceneView& View) const;
	void UpdateSurfaces(FFrame& F);
	void OnWorldCleanup(UWorld* World, bool bSessionEnded, bool bCleanupResources);

	TMap<UWorld*, TUniquePtr<FFumenGeometry>> Geometry; // game thread

	// Render thread only.
	TMap<uint32, FViewHistory> Histories; // by view state
	TSharedPtr<FFumenSceneData, ESPMode::ThreadSafe> Scene; // of the family being rendered
	bool bSky = false; // that family wants sky light
	FDelegateHandle WorldCleanup;
};
