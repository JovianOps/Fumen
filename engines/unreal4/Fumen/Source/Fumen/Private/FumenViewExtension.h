#pragma once

#include "RendererInterface.h"
#include "SceneViewExtension.h"

/**
 * Runs Fumen after lighting, before post-processing: voxel update/inject/light (global distance field), trace, temporal, denoise, composite.
 * Settings are r.Fumen.* console variables. Requires deferred shading without Substrate.
 */
class FFumenViewExtension : public FSceneViewExtensionBase
{
public:
	FFumenViewExtension(const FAutoRegister& AutoRegister) : FSceneViewExtensionBase(AutoRegister) {}

	/** Frees the cached textures. Call before the last reference goes: they may only be freed on the render thread. */
	void ReleaseHistories();

	virtual void SetupViewFamily(FSceneViewFamily& InViewFamily) override {}
	virtual void SetupView(FSceneViewFamily& InViewFamily, FSceneView& InView) override {}
	virtual void BeginRenderViewFamily(FSceneViewFamily& InViewFamily) override {}
	// Pure virtual in UE4.27 (UE5 gives them defaults).
	virtual void PreRenderViewFamily_RenderThread(FRHICommandListImmediate& RHICmdList, FSceneViewFamily& InViewFamily) override {}
	virtual void PreRenderView_RenderThread(FRHICommandListImmediate& RHICmdList, FSceneView& InView) override {}
	virtual void PrePostProcessPass_RenderThread(FRDGBuilder& GraphBuilder, const FSceneView& View, const FPostProcessingInputs& Inputs) override;

protected:
	virtual bool IsActiveThisFrame_Internal(const FSceneViewExtensionContext& Context) const override;

private:
	struct FViewHistory
	{
		TRefCountPtr<IPooledRenderTarget> GI; // last frame's accumulated GI
		TRefCountPtr<IPooledRenderTarget> Voxels[2];
		FIntVector VoxelOrigin[2] = { FIntVector::ZeroValue, FIntVector::ZeroValue };
		float VoxelSize[2] = { 0.f, 0.f };
		int32 VoxelResolution = 0;
	};

	// shortcut: entries for closed views are never removed; prune by last-used frame if editors open many viewports.
	TMap<uint32, FViewHistory> Histories; // render thread only, keyed by view state
};
