#include "FumenViewExtension.h"

#include "GlobalDistanceFieldParameters.h"
#include "GlobalShader.h"
#include "PostProcess/PostProcessing.h"
#include "RenderGraphBuilder.h"
#include "RenderGraphUtils.h"
#include "RenderTargetPool.h"
#include "RenderUtils.h"
#include "RenderingThread.h"
#include "SceneRendering.h"
#include "SceneRenderTargetParameters.h"
#include "ShaderParameterStruct.h"
#include "SystemTextures.h"

// Units are centimeters (Unreal world units).
static TAutoConsoleVariable<int32> CVarEnable(TEXT("r.Fumen"), 1, TEXT("Enable Fumen SSGI."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarIntensity(TEXT("r.Fumen.Intensity"), 1.f, TEXT("Bounce light strength."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarAO(TEXT("r.Fumen.AOStrength"), 0.3f, TEXT("Darkening where rays hit nearby geometry."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarRays(TEXT("r.Fumen.RaysPerPixel"), 2, TEXT("Rays per trace pixel."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarSteps(TEXT("r.Fumen.Steps"), 16, TEXT("Screen march steps per ray."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarMaxDistance(TEXT("r.Fumen.MaxDistance"), 300.f, TEXT("Screen ray length (cm)."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarThickness(TEXT("r.Fumen.Thickness"), 30.f, TEXT("Assumed surface thickness (cm)."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarHalfRes(TEXT("r.Fumen.HalfRes"), 1, TEXT("Trace at half resolution."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarTemporalBlend(TEXT("r.Fumen.TemporalBlend"), 0.1f, TEXT("Weight of the new frame."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarDenoiseRadius(TEXT("r.Fumen.DenoiseRadius"), 1.5f, TEXT("Denoise radius in trace pixels; 0 disables."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarWorld(TEXT("r.Fumen.WorldFallback"), 1, TEXT("March the voxel radiance cache when screen rays miss."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarVoxelRes(TEXT("r.Fumen.VoxelResolution"), 64, TEXT("Voxels per axis (16-128)."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarVoxelSize(TEXT("r.Fumen.VoxelSize"), 25.f, TEXT("Fine voxel size (cm); coarse cascade uses 4x this size."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarWorldSteps(TEXT("r.Fumen.WorldSteps"), 48, TEXT("Voxel march steps per missed ray."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarMeshVoxels(TEXT("r.Fumen.MeshVoxelization"), 1,
	TEXT("Voxelize geometry from the global distance field so unseen surfaces bounce light. Needs mesh distance fields."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarVoxelAlbedo(TEXT("r.Fumen.VoxelAlbedo"), 0.5f, TEXT("Albedo assumed for distance-field voxels."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarShadowSteps(TEXT("r.Fumen.ShadowSteps"), 32, TEXT("Sun shadow distance field steps per voxel; 0 = unshadowed."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarVoxelDecay(TEXT("r.Fumen.VoxelDecay"), 0.97f, TEXT("Per-frame retention of cached voxels."), ECVF_RenderThreadSafe);

// One parameter struct for every kernel; each pass fills what it uses and the rest is stripped.
BEGIN_SHADER_PARAMETER_STRUCT(FFumenParameters, )
	SHADER_PARAMETER_STRUCT_REF(FViewUniformShaderParameters, View)
	SHADER_PARAMETER(FVector4, FumenParams)       // intensity, aoStrength, maxDistance, thickness
	SHADER_PARAMETER(FVector4, FumenParams2)      // rays, steps, temporalBlend, denoiseRadius
	SHADER_PARAMETER(FVector4, FumenTexel)        // 1/traceSize, traceSize
	SHADER_PARAMETER(FVector4, FumenVoxelParams)  // voxelSize, resolution, decay, worldSteps (0 = off)
	SHADER_PARAMETER(FVector4, FumenVoxelBounds)  // translated-world window min, extent
	SHADER_PARAMETER(FVector, FumenVoxelUVWOffset)
	SHADER_PARAMETER(FVector4, FumenVoxelParamsCoarse)
	SHADER_PARAMETER(FVector4, FumenVoxelBoundsCoarse)
	SHADER_PARAMETER(FVector, FumenVoxelUVWOffsetCoarse)
	SHADER_PARAMETER(FVector, FumenPreViewTranslation)
	SHADER_PARAMETER(FIntVector4, FumenVoxelOrigin)     // window min (voxel coords), w = reset
	SHADER_PARAMETER(FIntVector4, FumenVoxelPrevOrigin)
	SHADER_PARAMETER(FVector4, FumenLightParams)       // voxel albedo, shadow steps
	SHADER_PARAMETER(float, FumenFrame)
	SHADER_PARAMETER(float, FumenHistoryValid)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenSceneColor)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenDepth)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenGBufferA)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenGBufferC)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenTrace)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenHistory)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenGI)
	SHADER_PARAMETER_RDG_TEXTURE(Texture3D, FumenVoxels)
	SHADER_PARAMETER_RDG_TEXTURE(Texture3D, FumenVoxelsCoarse)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture2D<float4>, FumenOutput)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture3D<float4>, FumenOutputVoxels)
	SHADER_PARAMETER_SAMPLER(SamplerState, FumenPointClamp)
	SHADER_PARAMETER_SAMPLER(SamplerState, FumenLinearClamp)
	SHADER_PARAMETER_SAMPLER(SamplerState, FumenLinearWrap)
	// UE4.27 global distance field: loose parameters declared by GlobalDistanceFieldShared.ush for non-material shaders.
	SHADER_PARAMETER_TEXTURE(Texture3D, GlobalDistanceFieldTexture0)
	SHADER_PARAMETER_TEXTURE(Texture3D, GlobalDistanceFieldTexture1)
	SHADER_PARAMETER_TEXTURE(Texture3D, GlobalDistanceFieldTexture2)
	SHADER_PARAMETER_TEXTURE(Texture3D, GlobalDistanceFieldTexture3)
	SHADER_PARAMETER_SAMPLER(SamplerState, GlobalDistanceFieldSampler0)
	SHADER_PARAMETER_SAMPLER(SamplerState, GlobalDistanceFieldSampler1)
	SHADER_PARAMETER_SAMPLER(SamplerState, GlobalDistanceFieldSampler2)
	SHADER_PARAMETER_SAMPLER(SamplerState, GlobalDistanceFieldSampler3)
	SHADER_PARAMETER_ARRAY(FVector4, GlobalVolumeCenterAndExtent, [GMaxGlobalDistanceFieldClipmaps])
	SHADER_PARAMETER_ARRAY(FVector4, GlobalVolumeWorldToUVAddAndMul, [GMaxGlobalDistanceFieldClipmaps])
	SHADER_PARAMETER(float, GlobalVolumeDimension)
	SHADER_PARAMETER(float, GlobalVolumeTexelSize)
	SHADER_PARAMETER(float, MaxGlobalDistance)
END_SHADER_PARAMETER_STRUCT()

#define FUMEN_SHADER(ClassName, Entry) \
	class ClassName : public FGlobalShader \
	{ \
	public: \
		DECLARE_GLOBAL_SHADER(ClassName); \
		SHADER_USE_PARAMETER_STRUCT(ClassName, FGlobalShader); \
		using FParameters = FFumenParameters; \
		static bool ShouldCompilePermutation(const FGlobalShaderPermutationParameters& Parameters) \
		{ \
			return IsFeatureLevelSupported(Parameters.Platform, ERHIFeatureLevel::SM5); \
		} \
		static void ModifyCompilationEnvironment(const FGlobalShaderPermutationParameters& Parameters, FShaderCompilerEnvironment& OutEnvironment) \
		{ \
			FGlobalShader::ModifyCompilationEnvironment(Parameters, OutEnvironment); \
			/* Voxel passes read-modify-write RWTexture3D<float4>; UE4.27 D3D needs an explicit opt-in. */ \
			OutEnvironment.CompilerFlags.Add(CFLAG_AllowTypedUAVLoads); \
		} \
	}; \
	IMPLEMENT_GLOBAL_SHADER(ClassName, "/Plugin/Fumen/Private/Fumen.usf", Entry, SF_Compute);

FUMEN_SHADER(FFumenVoxelUpdateCS, "VoxelUpdateCS")
FUMEN_SHADER(FFumenVoxelInjectCS, "VoxelInjectCS")
FUMEN_SHADER(FFumenVoxelLightCS, "VoxelLightCS")
FUMEN_SHADER(FFumenTraceCS, "TraceCS")
FUMEN_SHADER(FFumenTemporalCS, "TemporalCS")
FUMEN_SHADER(FFumenDenoiseCS, "DenoiseCS")
FUMEN_SHADER(FFumenCompositeCS, "CompositeCS")

static void SetGlobalDistanceField(FFumenParameters& P, const FGlobalDistanceFieldParameterData& Data)
{
	FRHITexture* Black = GBlackVolumeTexture->TextureRHI.GetReference();
	FRHISamplerState* Wrap = TStaticSamplerState<SF_Bilinear, AM_Wrap, AM_Wrap, AM_Wrap>::GetRHI(); // scrolling clipmaps rely on wrap
	P.GlobalDistanceFieldTexture0 = Data.Textures[0] ? Data.Textures[0] : Black;
	P.GlobalDistanceFieldTexture1 = Data.Textures[1] ? Data.Textures[1] : Black;
	P.GlobalDistanceFieldTexture2 = Data.Textures[2] ? Data.Textures[2] : Black;
	P.GlobalDistanceFieldTexture3 = Data.Textures[3] ? Data.Textures[3] : Black;
	P.GlobalDistanceFieldSampler0 = Wrap;
	P.GlobalDistanceFieldSampler1 = Wrap;
	P.GlobalDistanceFieldSampler2 = Wrap;
	P.GlobalDistanceFieldSampler3 = Wrap;
	for (int32 i = 0; i < GMaxGlobalDistanceFieldClipmaps; ++i)
	{
		P.GlobalVolumeCenterAndExtent[i] = Data.CenterAndExtent[i];
		P.GlobalVolumeWorldToUVAddAndMul[i] = Data.WorldToUVAddAndMul[i];
	}
	P.GlobalVolumeDimension = Data.GlobalDFResolution;
	P.GlobalVolumeTexelSize = Data.GlobalDFResolution > 0.f ? 1.f / Data.GlobalDFResolution : 0.f;
	P.MaxGlobalDistance = Data.MaxDistance;
}

void FFumenViewExtension::ReleaseHistories()
{
	ENQUEUE_RENDER_COMMAND(FumenRelease)([this](FRHICommandListImmediate&) { Histories.Empty(); });
	FlushRenderingCommands();
}

bool FFumenViewExtension::IsActiveThisFrame_Internal(const FSceneViewExtensionContext& Context) const
{
	return CVarEnable.GetValueOnAnyThread() != 0;
}

void FFumenViewExtension::PrePostProcessPass_RenderThread(FRDGBuilder& GraphBuilder, const FSceneView& InView, const FPostProcessingInputs& Inputs)
{
	if (!InView.bIsViewInfo || !Inputs.SceneTextures || IsForwardShadingEnabled(InView.GetShaderPlatform()))
	{
		return;
	}
	const FViewInfo& View = static_cast<const FViewInfo&>(InView);
	const FSceneTextureUniformParameters* SceneTextures = Inputs.SceneTextures->GetParameters().GetContents();
	FRDGTextureRef SceneColor = SceneTextures->SceneColorTexture;
	FRDGTextureRef Depth = SceneTextures->SceneDepthTexture;
	FRDGTextureRef GBufferA = SceneTextures->GBufferATexture;
	FRDGTextureRef GBufferC = SceneTextures->GBufferCTexture;
	if (!SceneColor || !Depth || !GBufferA || !GBufferC)
	{
		return;
	}

	RDG_EVENT_SCOPE(GraphBuilder, "Fumen");
	const FIntRect Rect = View.ViewRect;
	const int32 Div = CVarHalfRes.GetValueOnRenderThread() ? 2 : 1;
	const FIntPoint TraceSize(FMath::Max(1, Rect.Width() / Div), FMath::Max(1, Rect.Height() / Div));
	FViewHistory& History = Histories.FindOrAdd(View.State ? View.State->GetViewKey() : 0);

	// History: last frame's accumulated GI, if it still matches.
	const bool bHistoryValid = History.GI.IsValid() && History.GI->GetDesc().Extent == TraceSize && !View.bCameraCut;
	FRDGTextureRef HistoryTex = bHistoryValid ? GraphBuilder.RegisterExternalTexture(History.GI) : GSystemTextures.GetBlackDummy(GraphBuilder);

	// Fine and 4x-coarser persistent caches share the configured voxel resolution.
	const int32 N = FMath::Clamp(CVarVoxelRes.GetValueOnRenderThread(), 16, 128);
	const float BaseVoxelSize = FMath::Max(CVarVoxelSize.GetValueOnRenderThread(), 0.01f);
	const float VoxelSizes[2] = { BaseVoxelSize, BaseVoxelSize * 4.f };
	bool bVoxelReset[2] = { false, false };
	FIntVector Origins[2];
	FIntVector PrevOrigins[2];
	FRDGTextureRef VoxelTex[2];
	const FVector CamPos = View.ViewMatrices.GetViewOrigin();
	for (int32 Cascade = 0; Cascade < 2; ++Cascade)
	{
		if (!History.Voxels[Cascade].IsValid() || History.VoxelResolution != N)
		{
			// UE4.27 RDG has no ConvertToExternalTexture: allocate from the pool so the cache outlives the graph.
			const FPooledRenderTargetDesc Desc = FPooledRenderTargetDesc::CreateVolumeDesc(N, N, N, PF_FloatRGBA, FClearValueBinding::Black,
				TexCreate_None, TexCreate_ShaderResource | TexCreate_UAV, false);
			GRenderTargetPool.FindFreeElement(GraphBuilder.RHICmdList, Desc, History.Voxels[Cascade],
				Cascade == 0 ? TEXT("Fumen.Voxels.Fine") : TEXT("Fumen.Voxels.Coarse"), ERenderTargetTransience::NonTransient);
			VoxelTex[Cascade] = GraphBuilder.RegisterExternalTexture(History.Voxels[Cascade]);
			bVoxelReset[Cascade] = true;
		}
		else
		{
			VoxelTex[Cascade] = GraphBuilder.RegisterExternalTexture(History.Voxels[Cascade]);
		}
		if (History.VoxelSize[Cascade] != VoxelSizes[Cascade])
		{
			History.VoxelSize[Cascade] = VoxelSizes[Cascade];
			bVoxelReset[Cascade] = true;
		}
		Origins[Cascade] = FIntVector(
			FMath::FloorToInt(CamPos.X / VoxelSizes[Cascade]) - N / 2,
			FMath::FloorToInt(CamPos.Y / VoxelSizes[Cascade]) - N / 2,
			FMath::FloorToInt(CamPos.Z / VoxelSizes[Cascade]) - N / 2);
		PrevOrigins[Cascade] = bVoxelReset[Cascade] ? Origins[Cascade] : History.VoxelOrigin[Cascade];
		History.VoxelOrigin[Cascade] = Origins[Cascade];
	}
	History.VoxelResolution = N;
	const bool bWorld = CVarWorld.GetValueOnRenderThread() != 0;

	// Shaders work in translated world space (camera-relative) for precision.
	const FVector PreViewTranslation = View.ViewMatrices.GetPreViewTranslation();

	FGlobalShaderMap* ShaderMap = GetGlobalShaderMap(View.GetFeatureLevel());
	auto MakeParams = [&](int32 Cascade)
	{
		const double Extent = double(N) * VoxelSizes[Cascade];
		const FVector VoxelMinTranslated = FVector(Origins[Cascade]) * VoxelSizes[Cascade] + PreViewTranslation;
		const double CoarseExtent = double(N) * VoxelSizes[1];
		const FVector CoarseVoxelMinTranslated = FVector(Origins[1]) * VoxelSizes[1] + PreViewTranslation;
		FFumenParameters* P = GraphBuilder.AllocParameters<FFumenParameters>();
		P->View = View.ViewUniformBuffer;
		P->FumenParams = FVector4(CVarIntensity.GetValueOnRenderThread(), CVarAO.GetValueOnRenderThread(),
			CVarMaxDistance.GetValueOnRenderThread(), CVarThickness.GetValueOnRenderThread());
		P->FumenParams2 = FVector4(FMath::Clamp(CVarRays.GetValueOnRenderThread(), 1, 8), FMath::Clamp(CVarSteps.GetValueOnRenderThread(), 4, 64),
			CVarTemporalBlend.GetValueOnRenderThread(), CVarDenoiseRadius.GetValueOnRenderThread());
		P->FumenTexel = FVector4(1.f / TraceSize.X, 1.f / TraceSize.Y, TraceSize.X, TraceSize.Y);
		P->FumenVoxelParams = FVector4(VoxelSizes[Cascade], N, CVarVoxelDecay.GetValueOnRenderThread(), bWorld ? FMath::Clamp(CVarWorldSteps.GetValueOnRenderThread(), 4, 128) : 0);
		P->FumenVoxelBounds = FVector4(FVector(VoxelMinTranslated), float(Extent));
		P->FumenVoxelUVWOffset = FVector(-PreViewTranslation / Extent); // keeps the toroidal layout world-stable
		P->FumenVoxelParamsCoarse = FVector4(VoxelSizes[1], N, CVarVoxelDecay.GetValueOnRenderThread(), bWorld ? FMath::Clamp(CVarWorldSteps.GetValueOnRenderThread(), 4, 128) : 0);
		P->FumenVoxelBoundsCoarse = FVector4(FVector(CoarseVoxelMinTranslated), float(CoarseExtent));
		P->FumenVoxelUVWOffsetCoarse = FVector(-PreViewTranslation / CoarseExtent);
		P->FumenPreViewTranslation = FVector(PreViewTranslation);
		P->FumenVoxelOrigin = FIntVector4(Origins[Cascade].X, Origins[Cascade].Y, Origins[Cascade].Z, bVoxelReset[Cascade] ? 1 : 0);
		P->FumenVoxelPrevOrigin = FIntVector4(PrevOrigins[Cascade].X, PrevOrigins[Cascade].Y, PrevOrigins[Cascade].Z, 0);
		P->FumenLightParams = FVector4(CVarVoxelAlbedo.GetValueOnRenderThread(), FMath::Clamp(CVarShadowSteps.GetValueOnRenderThread(), 0, 64), 0, 0);
		P->FumenFrame = float(View.Family->FrameNumber % 1024);
		P->FumenHistoryValid = bHistoryValid ? 1.f : 0.f;
		P->FumenSceneColor = SceneColor;
		P->FumenVoxels = VoxelTex[0];
		P->FumenVoxelsCoarse = VoxelTex[1];
		P->FumenDepth = Depth;
		P->FumenGBufferA = GBufferA;
		P->FumenGBufferC = GBufferC;
		P->FumenPointClamp = TStaticSamplerState<SF_Point, AM_Clamp, AM_Clamp, AM_Clamp>::GetRHI();
		P->FumenLinearClamp = TStaticSamplerState<SF_Bilinear, AM_Clamp, AM_Clamp, AM_Clamp>::GetRHI();
		P->FumenLinearWrap = TStaticSamplerState<SF_Bilinear, AM_Wrap, AM_Wrap, AM_Wrap>::GetRHI();
		SetGlobalDistanceField(*P, FGlobalDistanceFieldParameterData()); // bound but unread outside VoxelLight
		return P;
	};

	const FRDGTextureDesc GIDesc = FRDGTextureDesc::Create2D(TraceSize, PF_FloatRGBA, FClearValueBinding::Black, TexCreate_ShaderResource | TexCreate_UAV);
	FRDGTextureRef Trace = GraphBuilder.CreateTexture(GIDesc, TEXT("Fumen.Trace"));
	FRDGTextureRef Accumulated = GraphBuilder.CreateTexture(GIDesc, TEXT("Fumen.Accumulated"));
	FRDGTextureRef Denoised = GraphBuilder.CreateTexture(GIDesc, TEXT("Fumen.Denoised"));
	const FIntVector TraceGroups = FComputeShaderUtils::GetGroupCount(TraceSize, 8);

	if (bWorld)
	{
		for (int32 Cascade = 0; Cascade < 2; ++Cascade)
		{
			FFumenParameters* P = MakeParams(Cascade);
			P->FumenOutputVoxels = GraphBuilder.CreateUAV(VoxelTex[Cascade]);
			FComputeShaderUtils::AddPass(GraphBuilder, RDG_EVENT_NAME("VoxelUpdate"), ERDGPassFlags::Compute | ERDGPassFlags::NeverCull,
				TShaderMapRef<FFumenVoxelUpdateCS>(ShaderMap), P, FComputeShaderUtils::GetGroupCount(FIntVector(N), FIntVector(4)));
			GraphBuilder.QueueTextureExtraction(VoxelTex[Cascade], &History.Voxels[Cascade]);

			P = MakeParams(Cascade);
			P->FumenOutputVoxels = GraphBuilder.CreateUAV(VoxelTex[Cascade]);
			FComputeShaderUtils::AddPass(GraphBuilder, RDG_EVENT_NAME("VoxelInject"), ERDGPassFlags::Compute | ERDGPassFlags::NeverCull,
				TShaderMapRef<FFumenVoxelInjectCS>(ShaderMap), P, TraceGroups);

			// After inject, so radiance the camera saw stays in front of estimated lighting.
			// The global distance field exists only when something requests it (DFAO: r.DistanceFieldAO 1); otherwise skip.
			if (CVarMeshVoxels.GetValueOnRenderThread() != 0 && View.GlobalDistanceFieldInfo.bInitialized)
			{
				P = MakeParams(Cascade);
				P->FumenOutputVoxels = GraphBuilder.CreateUAV(VoxelTex[Cascade]);
				SetGlobalDistanceField(*P, View.GlobalDistanceFieldInfo.ParameterData);
				FComputeShaderUtils::AddPass(GraphBuilder, RDG_EVENT_NAME("VoxelLight"), ERDGPassFlags::Compute | ERDGPassFlags::NeverCull,
					TShaderMapRef<FFumenVoxelLightCS>(ShaderMap), P, FComputeShaderUtils::GetGroupCount(FIntVector(N), FIntVector(4)));
			}
		}
	}
	{
		FFumenParameters* P = MakeParams(0);
		P->FumenVoxels = VoxelTex[0];
		P->FumenVoxelsCoarse = VoxelTex[1];
		P->FumenOutput = GraphBuilder.CreateUAV(Trace);
		FComputeShaderUtils::AddPass(GraphBuilder, RDG_EVENT_NAME("Trace"), TShaderMapRef<FFumenTraceCS>(ShaderMap), P, TraceGroups);
	}
	{
		FFumenParameters* P = MakeParams(0);
		P->FumenTrace = Trace;
		P->FumenHistory = HistoryTex;
		P->FumenOutput = GraphBuilder.CreateUAV(Accumulated);
		FComputeShaderUtils::AddPass(GraphBuilder, RDG_EVENT_NAME("Temporal"), TShaderMapRef<FFumenTemporalCS>(ShaderMap), P, TraceGroups);
		GraphBuilder.QueueTextureExtraction(Accumulated, &History.GI);
	}
	{
		FFumenParameters* P = MakeParams(0);
		P->FumenGI = Accumulated;
		P->FumenOutput = GraphBuilder.CreateUAV(Denoised);
		FComputeShaderUtils::AddPass(GraphBuilder, RDG_EVENT_NAME("Denoise"), TShaderMapRef<FFumenDenoiseCS>(ShaderMap), P, TraceGroups);
	}
	{
		// Composite into a UAV copy of scene color, then copy the view rect back.
		FRDGTextureDesc OutDesc = SceneColor->Desc;
		OutDesc.Flags |= TexCreate_UAV;
		FRDGTextureRef Output = GraphBuilder.CreateTexture(OutDesc, TEXT("Fumen.Output"));

		FFumenParameters* P = MakeParams(0);
		P->FumenGI = Denoised;
		P->FumenOutput = GraphBuilder.CreateUAV(Output);
		FComputeShaderUtils::AddPass(GraphBuilder, RDG_EVENT_NAME("Composite"), TShaderMapRef<FFumenCompositeCS>(ShaderMap), P,
			FComputeShaderUtils::GetGroupCount(Rect.Size(), 8));

		FRHICopyTextureInfo Copy;
		Copy.SourcePosition = FIntVector(Rect.Min.X, Rect.Min.Y, 0);
		Copy.DestPosition = Copy.SourcePosition;
		Copy.Size = FIntVector(Rect.Width(), Rect.Height(), 1);
		AddCopyTexturePass(GraphBuilder, Output, SceneColor, Copy);
	}
}
