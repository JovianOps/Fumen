#include "FumenViewExtension.h"

#include "DataDrivenShaderPlatformInfo.h"
#include "Engine/World.h"
#include "FumenGeometry.h"
#include "GlobalShader.h"
#include "LightSceneInfo.h"
#include "LightSceneProxy.h"
#include "PostProcess/PostProcessInputs.h"
#include "RenderGraphBuilder.h"
#include "RenderGraphUtils.h"
#include "RenderUtils.h"
#include "RenderingThread.h"
#include "ScenePrivate.h"
#include "SceneProxies/SkyLightSceneProxy.h"
#include "SceneRendering.h"
#include "SceneRenderTargetParameters.h"
#include "ShaderParameterStruct.h"
#include "SystemTextures.h"

// Units are centimeters (Unreal world units).
static TAutoConsoleVariable<int32> CVarEnable(TEXT("r.Fumen"), 1, TEXT("Global illumination and reflections. 0 off, 1 Fumen Fast, 2 Fumen Ultra: more realistic, many times slower, needs over 1 GB of video memory."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarIntensity(TEXT("r.Fumen.Intensity"), 1.f, TEXT("Bounce light strength; 1 is physically right."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarAO(TEXT("r.Fumen.AOStrength"), 0.f, TEXT("Extra darkening where rays hit nearby geometry."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarRays(TEXT("r.Fumen.RaysPerPixel"), 1, TEXT("Rays per trace pixel."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarSteps(TEXT("r.Fumen.Steps"), 16, TEXT("Screen march steps per ray."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarMaxDistance(TEXT("r.Fumen.MaxDistance"), 300.f, TEXT("Screen ray length (cm)."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarThickness(TEXT("r.Fumen.Thickness"), 30.f, TEXT("Assumed surface thickness (cm)."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarHalfRes(TEXT("r.Fumen.HalfRes"), 1, TEXT("Trace at half resolution."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarTemporalBlend(TEXT("r.Fumen.TemporalBlend"), 0.1f, TEXT("Weight of the new frame while light changes."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarDenoiseRadius(TEXT("r.Fumen.DenoiseRadius"), 1.5f, TEXT("Denoise radius in trace pixels; 0 disables."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarDenoisePasses(TEXT("r.Fumen.DenoisePasses"), 3, TEXT("Denoise passes, each twice as wide as the last."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarContact(TEXT("r.Fumen.ContactShadows"), 25.f, TEXT("Reach of the small shadows put back into the bounce light after denoising (cm); 0 disables."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarWorld(TEXT("r.Fumen.WorldFallback"), 1, TEXT("Keep lit voxels of the scene, for light from surfaces off screen, sky occlusion and more than one bounce."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarReflections(TEXT("r.Fumen.Reflections"), 1, TEXT("Trace reflections."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarReflectionRoughness(TEXT("r.Fumen.ReflectionMaxRoughness"), 0.4f, TEXT("Rougher surfaces reflect the bounce light instead of tracing."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarVoxelRes(TEXT("r.Fumen.VoxelResolution"), 64, TEXT("Voxels per axis of each window (32-128)."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<float> CVarVoxelSize(TEXT("r.Fumen.VoxelSize"), 12.5f, TEXT("Finest voxel size (cm); the other two windows use 4x and 16x."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarUpdates(TEXT("r.Fumen.SurfaceUpdates"), 8192, TEXT("Voxel faces relit per window per frame."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarBounceRays(TEXT("r.Fumen.BounceRays"), 1, TEXT("Bounce rays per relit face."), ECVF_RenderThreadSafe);
static TAutoConsoleVariable<int32> CVarMaxTriangles(TEXT("r.Fumen.MaxTriangles"), 2000000, TEXT("Triangles voxelized at most, counting every instance."), ECVF_Default);

static constexpr float CascadeScale = 4.f;
// Fumen Ultra raises these settings to at least this quality; the rest stay as set.
static bool IsUltra() { return CVarEnable.GetValueOnAnyThread() > 1; }
template <typename T> static T AtLeast(TAutoConsoleVariable<T>& Setting, T Ultra) { const T Value = Setting.GetValueOnAnyThread(); return IsUltra() ? FMath::Max(Value, Ultra) : Value; }
template <typename T> static T AtMost(TAutoConsoleVariable<T>& Setting, T Ultra) { const T Value = Setting.GetValueOnAnyThread(); return IsUltra() ? FMath::Min(Value, Ultra) : Value; }

static constexpr int32 OriginSnap = 4;        // windows move in steps, so walking does not re-voxelize every frame
static constexpr int32 MaxLights = 32;
static constexpr int32 LightStride = 4;       // float4 per light
static constexpr float SharpFrames = 24.f;     // pixels that averaged more get less blur
static constexpr float SettledFrames = 128.f; // averaged once nothing in the scene changes

// One parameter struct for every kernel; each pass fills what it uses and the rest is stripped.
BEGIN_SHADER_PARAMETER_STRUCT(FFumenParameters, )
	SHADER_PARAMETER_STRUCT_REF(FViewUniformShaderParameters, View)
	SHADER_PARAMETER(FVector4f, FumenParams)
	SHADER_PARAMETER(FVector4f, FumenParams2)
	SHADER_PARAMETER(FVector4f, FumenTexel)
	SHADER_PARAMETER(FVector4f, FumenMisc)
	SHADER_PARAMETER(FVector4f, FumenScene)
	SHADER_PARAMETER_ARRAY(FVector4f, FumenCascade, [3])
	SHADER_PARAMETER(FIntVector4, FumenOrigin)
	SHADER_PARAMETER(FIntVector4, FumenPrevOrigin)
	SHADER_PARAMETER(FVector3f, FumenPreViewTranslation)
	SHADER_PARAMETER(FVector4f, FumenSkyColor)
	SHADER_PARAMETER(FVector4f, FumenSettle)
	SHADER_PARAMETER(FVector4f, FumenBlur)
	SHADER_PARAMETER(float, FumenLimit)
	SHADER_PARAMETER(float, FumenCrease)
	SHADER_PARAMETER(int32, FumenGroupStart)
	SHADER_PARAMETER_TEXTURE(TextureCube, FumenSky)
	SHADER_PARAMETER_SAMPLER(SamplerState, FumenSkySampler)
	SHADER_PARAMETER_SAMPLER(SamplerState, FumenPointClamp)
	SHADER_PARAMETER_SAMPLER(SamplerState, FumenLinearClamp)
	// Surfaces
	SHADER_PARAMETER_RDG_TEXTURE(Texture3D<int>, FumenFaces)
	SHADER_PARAMETER_RDG_TEXTURE(Texture3D<int>, FumenRadiance)
	SHADER_PARAMETER_RDG_TEXTURE(Texture3D<uint>, FumenDistance)
	SHADER_PARAMETER_RDG_TEXTURE(Texture3D<uint>, FumenDistanceSource)
	SHADER_PARAMETER_RDG_TEXTURE(Texture3D<float4>, FumenConeFine)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture3D<int>, FumenFacesRW)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture3D<int>, FumenCoverageRW)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture3D<int>, FumenRadianceRW)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture3D<int>, FumenRadianceOut)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture3D<int>, FumenIndirectRW)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture3D<uint>, FumenDistanceRW)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture3D<float4>, FumenConeRW)
	SHADER_PARAMETER_RDG_BUFFER_SRV(StructuredBuffer<float3>, FumenVertices)
	SHADER_PARAMETER_RDG_BUFFER_SRV(StructuredBuffer<int>, FumenIndices)
	SHADER_PARAMETER_RDG_BUFFER_SRV(StructuredBuffer<int4>, FumenChunks)
	SHADER_PARAMETER_RDG_BUFFER_SRV(StructuredBuffer<float4>, FumenInstances)
	SHADER_PARAMETER_RDG_BUFFER_SRV(StructuredBuffer<float4>, FumenMaterials)
	SHADER_PARAMETER_RDG_BUFFER_SRV(StructuredBuffer<float4>, FumenLights)
	SHADER_PARAMETER_RDG_BUFFER_SRV(StructuredBuffer<int>, FumenFaceList)
	SHADER_PARAMETER_RDG_BUFFER_SRV(StructuredBuffer<int>, FumenFaceCountRO)
	SHADER_PARAMETER_RDG_BUFFER_UAV(RWStructuredBuffer<int>, FumenFaceListRW)
	SHADER_PARAMETER_RDG_BUFFER_UAV(RWStructuredBuffer<int>, FumenFaceCount)
	SHADER_PARAMETER_RDG_BUFFER_UAV(RWStructuredBuffer<uint>, FumenSeen)
	SHADER_PARAMETER_RDG_BUFFER_UAV(RWStructuredBuffer<float4>, FumenMaterialsRW)
	// Screen
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenSceneColor)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenDepth)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenGBufferA)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenGBufferB)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenGBufferC)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenVelocity)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenGeometry)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenColor)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenInput)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenReflection)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenHistory)
	SHADER_PARAMETER_RDG_TEXTURE(Texture2D, FumenInfo)
	SHADER_PARAMETER_RDG_TEXTURE(Texture3D, FumenCone0)
	SHADER_PARAMETER_RDG_TEXTURE(Texture3D, FumenCone1)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture2D<float4>, FumenOutput)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture2D<float2>, FumenInfoOut)
	SHADER_PARAMETER_RDG_TEXTURE_UAV(RWTexture2D<float4>, FumenLit)
END_SHADER_PARAMETER_STRUCT()

#define FUMEN_SHADER(ClassName, File, Entry, Define) \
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
			OutEnvironment.SetDefine(TEXT(Define), 1); \
		} \
	}; \
	IMPLEMENT_GLOBAL_SHADER(ClassName, "/Plugin/Fumen/Private/" File, Entry, SF_Compute);

FUMEN_SHADER(FFumenClearCS, "FumenScene.usf", "ClearCS", "FUMEN_ONE_KERNEL")
FUMEN_SHADER(FFumenVoxelizeCS, "FumenScene.usf", "VoxelizeCS", "FUMEN_ONE_KERNEL")
FUMEN_SHADER(FFumenDistanceCS, "FumenScene.usf", "DistanceCS", "FUMEN_ONE_KERNEL")
FUMEN_SHADER(FFumenListCS, "FumenScene.usf", "ListCS", "FUMEN_ONE_KERNEL")
FUMEN_SHADER(FFumenLightCS, "FumenScene.usf", "LightCS", "FUMEN_WRITE_RADIANCE")
FUMEN_SHADER(FFumenConeBuildCS, "FumenScene.usf", "ConeBuildCS", "FUMEN_ONE_KERNEL")
FUMEN_SHADER(FFumenLearnCS, "FumenView.usf", "LearnCS", "FUMEN_ONE_KERNEL")
FUMEN_SHADER(FFumenLearnResolveCS, "FumenView.usf", "LearnResolveCS", "FUMEN_ONE_KERNEL")
FUMEN_SHADER(FFumenPrepareCS, "FumenView.usf", "PrepareCS", "FUMEN_ONE_KERNEL")
FUMEN_SHADER(FFumenTraceCS, "FumenView.usf", "TraceCS", "FUMEN_PACKED_GEOMETRY")
FUMEN_SHADER(FFumenReflectCS, "FumenView.usf", "ReflectCS", "FUMEN_PACKED_GEOMETRY")
FUMEN_SHADER(FFumenTemporalCS, "FumenView.usf", "TemporalCS", "FUMEN_ONE_KERNEL")
FUMEN_SHADER(FFumenDenoiseCS, "FumenView.usf", "DenoiseCS", "FUMEN_PACKED_GEOMETRY")
FUMEN_SHADER(FFumenCompositeCS, "FumenView.usf", "CompositeCS", "FUMEN_ONE_KERNEL")

struct FFumenViewExtension::FFrame
{
	FRDGBuilder& GraphBuilder;
	const FViewInfo& View;
	FFumenSceneData& Scene;
	FViewHistory& History;
	FGlobalShaderMap* ShaderMap;
	FFumenParameters Common; // copied into every pass
	FIntPoint TraceSize;
	bool bWorld = false;

	FFrame(FRDGBuilder& InGraphBuilder, const FViewInfo& InView, FFumenSceneData& InScene, FViewHistory& InHistory)
		: GraphBuilder(InGraphBuilder), View(InView), Scene(InScene), History(InHistory), ShaderMap(GetGlobalShaderMap(InView.GetFeatureLevel()))
	{
		const int32 Div = AtMost(CVarHalfRes, 0) ? 2 : 1;
		TraceSize = FIntPoint(FMath::Max(1, View.ViewRect.Width() / Div), FMath::Max(1, View.ViewRect.Height() / Div));
		Common.View = View.ViewUniformBuffer;
		Common.FumenParams = FVector4f(CVarIntensity.GetValueOnRenderThread(), CVarAO.GetValueOnRenderThread(),
			CVarMaxDistance.GetValueOnRenderThread(), CVarThickness.GetValueOnRenderThread());
		Common.FumenParams2 = FVector4f(FMath::Clamp(AtLeast(CVarRays, 4), 1, 8), FMath::Clamp(AtLeast(CVarSteps, 64), 4, 64),
			0, CVarReflections.GetValueOnRenderThread() ? FMath::Clamp(AtLeast(CVarReflectionRoughness, 1.f), 0.f, 1.f) : 0.f);
		Common.FumenTexel = FVector4f(1.f / TraceSize.X, 1.f / TraceSize.Y, TraceSize.X, TraceSize.Y);
		Common.FumenMisc = FVector4f(View.Family->FrameNumber % 1024, 0, 0, 1);
		Common.FumenPreViewTranslation = FVector3f(View.ViewMatrices.GetPreViewTranslation());
		Common.FumenSky = GBlackTextureCube->TextureRHI;
		Common.FumenSkySampler = TStaticSamplerState<SF_Trilinear, AM_Clamp, AM_Clamp, AM_Clamp>::GetRHI();
		Common.FumenPointClamp = TStaticSamplerState<SF_Point, AM_Clamp, AM_Clamp, AM_Clamp>::GetRHI();
		Common.FumenLinearClamp = TStaticSamplerState<SF_Bilinear, AM_Clamp, AM_Clamp, AM_Clamp>::GetRHI();
		SetCascades();
	}

	void SetCascades()
	{
		Common.FumenScene = FVector4f(History.Resolution, FMath::Clamp(AtLeast(CVarUpdates, 32768), 64, 1 << 20),
			FMath::Clamp(AtLeast(CVarBounceRays, 2), 1, 8), History.Lights.Num() / LightStride);
		for (int32 c = 0; c < Cascades; c++)
		{
			Common.FumenCascade[c] = FVector4f(History.Origin[c].X, History.Origin[c].Y, History.Origin[c].Z, History.Size[c]);
		}
	}

	// Makes the lit voxels readable by every later pass.
	void BindSurfaces()
	{
		Common.FumenFaces = GraphBuilder.RegisterExternalTexture(History.Faces);
		Common.FumenDistance = GraphBuilder.RegisterExternalTexture(History.Distance);
		Common.FumenInstances = Buffer(Scene.InstanceBuffer);
		Common.FumenMaterials = Buffer(Scene.Materials);
	}

	FRDGBufferSRVRef Buffer(const TRefCountPtr<FRDGPooledBuffer>& Pooled) { return GraphBuilder.CreateSRV(GraphBuilder.RegisterExternalBuffer(Pooled)); }
	FRDGTextureUAVRef UAV(const TRefCountPtr<IPooledRenderTarget>& Pooled) { return GraphBuilder.CreateUAV(GraphBuilder.RegisterExternalTexture(Pooled)); }

	FRDGTextureRef Screen(const TCHAR* Name, EPixelFormat Format = PF_FloatRGBA)
	{
		return GraphBuilder.CreateTexture(FRDGTextureDesc::Create2D(TraceSize, Format, FClearValueBinding::Black, TexCreate_ShaderResource | TexCreate_UAV), Name);
	}

	FFumenParameters* Params()
	{
		FFumenParameters* P = GraphBuilder.AllocParameters<FFumenParameters>();
		*P = Common;
		return P;
	}

	template <typename TShader>
	void Add(const TCHAR* Name, FFumenParameters* P, const FIntVector& Groups)
	{
		TShaderMapRef<TShader> Shader(ShaderMap);
		ClearUnusedGraphResources(Shader, P);
		FComputeShaderUtils::AddPass(GraphBuilder, RDG_EVENT_NAME("%s", Name), ERDGPassFlags::Compute | ERDGPassFlags::NeverCull, Shader, P, Groups);
	}

	template <typename TShader>
	void AddScreen(const TCHAR* Name, FFumenParameters* P, FRDGTextureRef Target)
	{
		P->FumenOutput = GraphBuilder.CreateUAV(Target);
		Add<TShader>(Name, P, FComputeShaderUtils::GetGroupCount(TraceSize, 8));
	}

	FRDGTextureRef Accumulate(const TCHAR* Name, FRDGTextureRef Samples, FScreenHistory& Kept, float Settled)
	{
		FRDGTextureRef Result = Screen(TEXT("Fumen.Accumulated"));
		Info = Screen(TEXT("Fumen.Info"), PF_G16R16F);
		const float Least = 1.f / FMath::Clamp(CVarTemporalBlend.GetValueOnRenderThread(), 0.001f, 1.f);
		FFumenParameters* P = Params();
		P->FumenInput = Samples;
		// A history that does not exist yet is never read, but has to be bound.
		P->FumenHistory = Common.FumenMisc.Y > 0 ? GraphBuilder.RegisterExternalTexture(Kept.Color) : GSystemTextures.GetBlackDummy(GraphBuilder);
		P->FumenInfo = Common.FumenMisc.Y > 0 ? GraphBuilder.RegisterExternalTexture(Kept.Info) : GSystemTextures.GetBlackDummy(GraphBuilder);
		P->FumenInfoOut = GraphBuilder.CreateUAV(Info);
		P->FumenSettle = FVector4f(FMath::Lerp(Least, FMath::Max(Least, SettledFrames), Settled), 2 + 6 * Settled, 0, 0);
		AddScreen<FFumenTemporalCS>(Name, P, Result);
		GraphBuilder.QueueTextureExtraction(Result, &Kept.Color);
		GraphBuilder.QueueTextureExtraction(Info, &Kept.Info);
		return Result;
	}

	FRDGTextureRef Info = nullptr; // of the last Accumulate

	FRDGTextureRef Blur(const TCHAR* Name, FRDGTextureRef Source, float Radius, bool bByRoughness)
	{
		FRDGTextureRef Result = Screen(TEXT("Fumen.Filtered"));
		FFumenParameters* P = Params();
		P->FumenInput = Source;
		P->FumenInfo = Info;
		P->FumenBlur = FVector4f(Radius, bByRoughness ? 1 : 0, SharpFrames, 0);
		AddScreen<FFumenDenoiseCS>(Name, P, Result);
		return Result;
	}
};

FFumenViewExtension::FFumenViewExtension(const FAutoRegister& AutoRegister) : FSceneViewExtensionBase(AutoRegister)
{
	WorldCleanup = FWorldDelegates::OnWorldCleanup.AddRaw(this, &FFumenViewExtension::OnWorldCleanup);
}

FFumenViewExtension::~FFumenViewExtension()
{
	FWorldDelegates::OnWorldCleanup.Remove(WorldCleanup);
}

void FFumenViewExtension::OnWorldCleanup(UWorld* World, bool, bool)
{
	if (const TUniquePtr<FFumenGeometry>* Found = Geometry.Find(World))
	{
		ENQUEUE_RENDER_COMMAND(FumenReleaseScene)([Data = (*Found)->Data](FRHICommandListImmediate&) { Data->Release(); });
		Geometry.Remove(World);
	}
}

void FFumenViewExtension::ReleaseHistories()
{
	for (const auto& Pair : Geometry)
	{
		ENQUEUE_RENDER_COMMAND(FumenReleaseScene)([Data = Pair.Value->Data](FRHICommandListImmediate&) { Data->Release(); });
	}
	Geometry.Empty();
	ENQUEUE_RENDER_COMMAND(FumenRelease)([this](FRHICommandListImmediate&)
	{
		Histories.Empty();
		Scene.Reset();
	});
	FlushRenderingCommands();
}

bool FFumenViewExtension::IsActiveThisFrame_Internal(const FSceneViewExtensionContext& Context) const
{
	return CVarEnable.GetValueOnAnyThread() != 0;
}

bool FFumenViewExtension::CanRender(const FSceneView& View) const
{
	return View.bIsViewInfo && View.State && !View.bIsSceneCapture && !View.bIsReflectionCapture && !View.bIsPlanarReflection
		&& View.Family->EngineShowFlags.Lighting && !View.Family->EngineShowFlags.PathTracing
		&& !IsForwardShadingEnabled(View.GetShaderPlatform()) && !Substrate::IsSubstrateEnabled();
}

void FFumenViewExtension::BeginRenderViewFamily(FSceneViewFamily& InViewFamily)
{
	UWorld* World = InViewFamily.Scene ? InViewFamily.Scene->GetWorld() : nullptr;
	if (!World || InViewFamily.Views.IsEmpty() || !InViewFamily.Views[0]->State || InViewFamily.Views[0]->bIsSceneCapture)
	{
		return;
	}
	TUniquePtr<FFumenGeometry>& Meshes = Geometry.FindOrAdd(World);
	if (!Meshes)
	{
		Meshes = MakeUnique<FFumenGeometry>();
	}
	if (CVarWorld.GetValueOnGameThread())
	{
		Meshes->Update(World, CVarMaxTriangles.GetValueOnGameThread());
	}
	ENQUEUE_RENDER_COMMAND(FumenSetScene)([this, Data = Meshes->Data](FRHICommandListImmediate&) { Scene = Data; });
}

// Unreal adds sky light without knowing what hides the sky. Fumen's rays bring it in instead, so Unreal's part is
// switched off: here for stationary sky lights, which the base pass adds, and after the base pass for all others,
// because the engine still needs the flag to capture the sky.
void FFumenViewExtension::PreRenderViewFamily_RenderThread(FRDGBuilder& GraphBuilder, FSceneViewFamily& InViewFamily)
{
	bSky = InViewFamily.EngineShowFlags.SkyLighting;
	const FScene* RenderScene = InViewFamily.Scene ? InViewFamily.Scene->GetRenderScene() : nullptr;
	if (RenderScene && RenderScene->SkyLight && RenderScene->SkyLight->bWantsStaticShadowing && !RenderScene->SkyLight->bHasStaticLighting
		&& CVarWorld.GetValueOnRenderThread() && InViewFamily.Views.Num() && CanRender(*InViewFamily.Views[0]))
	{
		InViewFamily.EngineShowFlags.SetSkyLighting(false);
	}
}

void FFumenViewExtension::PostRenderBasePassDeferred_RenderThread(FRDGBuilder& GraphBuilder, FSceneView& InView, const FRenderTargetBindingSlots& RenderTargets,
	TRDGUniformBufferRef<FSceneTextureUniformParameters> SceneTextures)
{
	if (!CanRender(InView) || !CVarWorld.GetValueOnRenderThread())
	{
		return;
	}
	const FViewInfo& View = static_cast<const FViewInfo&>(InView);
	FSceneViewFamily& Family = const_cast<FSceneViewFamily&>(*View.Family);
	Family.EngineShowFlags.SetSkyLighting(false);
	Family.EngineShowFlags.SetReflectionEnvironment(false);

	FViewHistory* History = Histories.Find(View.State->GetViewKey());
	FRDGTextureRef Depth = RenderTargets.DepthStencil.GetTexture();
	if (!History || !Scene || History->Scene.Pin() != Scene || !History->IsWorldReady() || !Scene->InstanceBuffer || !Scene->Materials || !Depth || !RenderTargets[3].GetTexture())
	{
		return;
	}
	RDG_EVENT_SCOPE(GraphBuilder, "Fumen Materials");
	FFrame F(GraphBuilder, View, *Scene, *History);
	F.BindSurfaces();
	F.Common.FumenSceneColor = RenderTargets[0].GetTexture();
	F.Common.FumenGBufferA = RenderTargets[1].GetTexture();
	F.Common.FumenGBufferB = RenderTargets[2].GetTexture();
	F.Common.FumenGBufferC = RenderTargets[3].GetTexture();
	F.Common.FumenDepth = Depth;
	FFumenParameters* P = F.Params();
	P->FumenSeen = GraphBuilder.CreateUAV(GraphBuilder.RegisterExternalBuffer(Scene->Seen));
	F.Add<FFumenLearnCS>(TEXT("Learn"), P, FComputeShaderUtils::GetGroupCount(F.TraceSize, 64));
	P = F.Params();
	P->FumenSeen = GraphBuilder.CreateUAV(GraphBuilder.RegisterExternalBuffer(Scene->Seen));
	P->FumenMaterialsRW = GraphBuilder.CreateUAV(GraphBuilder.RegisterExternalBuffer(Scene->Materials));
	F.Add<FFumenLearnResolveCS>(TEXT("LearnResolve"), P, FIntVector(FFumenGeometry::MaxMaterials / 64, 1, 1));
	Scene->WatchLamps(GraphBuilder);
}

// The nearest lamps. OutSun (sun direction, sun color, sky color) only serves to notice changes.
static void CollectLights(const FScene& Scene, const FViewInfo& View, const FLinearColor& Sky, TArray<FVector4f>& Out, FVector4f OutSun[3])
{
	struct FNear { double Distance; const FLightSceneProxy* Proxy; };
	TArray<FNear, TInlineAllocator<64>> Near;
	const FVector Eye = View.ViewMatrices.GetViewOrigin();
	for (const FLightSceneInfoCompact& Compact : Scene.Lights)
	{
		const FLightSceneProxy* Proxy = Compact.LightSceneInfo->Proxy;
		if (Proxy->GetLightType() == LightType_Directional || Proxy->HasStaticLighting() || !Proxy->AffectGlobalIllumination() || Proxy->GetColor().IsAlmostBlack())
		{
			continue;
		}
		Near.Add({ FMath::Max(0.0, FVector::Dist(Proxy->GetOrigin(), Eye) - Proxy->GetRadius()), Proxy });
	}
	Near.Sort([](const FNear& A, const FNear& B) { return A.Distance < B.Distance; });
	for (int32 i = 0; i < FMath::Min(Near.Num(), MaxLights); i++)
	{
		FLightRenderParameters L;
		Near[i].Proxy->GetLightShaderParameters(L, ELightShaderParameterFlags::RectAsSpotLight);
		const FLinearColor Color = L.Color * (Near[i].Proxy->GetIndirectLightingScale() / PI);
		// The engine draws rect lights as spots with a steep falloff, which only suits translucency.
		const float Falloff = Near[i].Proxy->IsRectLight() ? 0.f : L.FalloffExponent;
		Out.Add(FVector4f(FVector3f(L.WorldPosition), L.InvRadius * L.InvRadius));
		Out.Add(FVector4f(Color.R, Color.G, Color.B, L.SpotAngles.Y));
		Out.Add(FVector4f(L.Direction, -L.SpotAngles.X * L.SpotAngles.Y));
		Out.Add(FVector4f(L.SourceRadius, Falloff, 0, 0));
	}
	OutSun[0] = FVector4f(View.CachedViewUniformShaderParameters->DirectionalLightDirection, 0);
	OutSun[1] = FVector4f(View.CachedViewUniformShaderParameters->DirectionalLightColor);
	OutSun[2] = FVector4f(Sky);
}

// Voxelizes at most one window per frame (the others keep their previous contents, which stay valid) and relights.
void FFumenViewExtension::UpdateSurfaces(FFrame& F)
{
	FRDGBuilder& GraphBuilder = F.GraphBuilder;
	FViewHistory& H = F.History;
	const int32 N = FMath::Clamp(FMath::RoundUpToPowerOfTwo(AtLeast(CVarVoxelRes, 128)), 32, 128);
	if (H.Resolution != N || H.Scene.Pin() != Scene)
	{
		const auto Make = [&](const TCHAR* Name, int32 X, int32 Y, int32 Z, EPixelFormat Format)
		{
			FRDGTextureRef Texture = GraphBuilder.CreateTexture(FRDGTextureDesc::Create3D(FIntVector(X, Y, Z), Format, FClearValueBinding::Black, TexCreate_ShaderResource | TexCreate_UAV), Name);
			FRDGTextureUAVRef Target = GraphBuilder.CreateUAV(Texture);
			if (Format == PF_FloatRGBA) AddClearUAVPass(GraphBuilder, Target, FVector4f(0, 0, 0, 0));
			else AddClearUAVPass(GraphBuilder, Target, FUintVector4(0, 0, 0, 0));
			return GraphBuilder.ConvertToExternalTexture(Texture);
		};
		H.Faces = Make(TEXT("Fumen.Faces"), N * Cascades, N, N * 6, PF_R32_SINT);
		H.Radiance = Make(TEXT("Fumen.Radiance"), N * Cascades, N, N * 6, PF_R32_SINT);
		H.Indirect = Make(TEXT("Fumen.Indirect"), N * Cascades, N, N * 12, PF_R32_SINT);
		H.Distance = Make(TEXT("Fumen.Distance"), N * Cascades, N, N, PF_R8_UINT);
		for (int32 i = 0; i < 2; i++)
		{
			const int32 M = (N >> i) + 2;
			H.Cone[i] = Make(TEXT("Fumen.Cone"), M * Cascades, M, M * 6, PF_FloatRGBA);
		}
		const auto MakeBuffer = [&](const TCHAR* Name, int32 Count)
		{
			FRDGBufferRef Buffer = GraphBuilder.CreateBuffer(FRDGBufferDesc::CreateStructuredDesc(sizeof(int32), Count), Name);
			AddClearUAVPass(GraphBuilder, GraphBuilder.CreateUAV(Buffer), 0u);
			return GraphBuilder.ConvertToExternalBuffer(Buffer);
		};
		H.FaceList = MakeBuffer(TEXT("Fumen.FaceList"), Cascades * N * N * N);
		H.FaceCount = MakeBuffer(TEXT("Fumen.FaceCount"), Cascades);
		H.Resolution = N;
		H.Scene = Scene;
		H.bConesReady = false;
		for (int32& Version : H.Version) Version = -1;
	}
	if (F.Scene.Chunks.IsEmpty() || !F.Scene.ChunkBuffer || !F.Scene.VertexBuffer)
	{
		return;
	}

	const FVector Eye = F.View.ViewMatrices.GetViewOrigin();
	int32 Rebuild = INDEX_NONE;
	bool bReset = false;
	FIntVector PrevOrigin = FIntVector::ZeroValue;
	for (int32 k = 0; k < Cascades && Rebuild == INDEX_NONE; k++)
	{
		const int32 c = (H.NextCascade + k) % Cascades;
		const float Cell = FMath::Max(CVarVoxelSize.GetValueOnRenderThread(), 0.1f) * FMath::Pow(CascadeScale, float(c));
		const FVector Snapped = Eye / (Cell * OriginSnap);
		const FIntVector Origin = FIntVector(FMath::RoundToInt32(Snapped.X), FMath::RoundToInt32(Snapped.Y), FMath::RoundToInt32(Snapped.Z)) * OriginSnap - FIntVector(N / 2);
		const bool bResized = H.Size[c] != Cell;
		if (H.Version[c] == F.Scene.Version && H.Origin[c] == Origin && !bResized)
		{
			continue;
		}
		Rebuild = c;
		bReset = bResized || H.Version[c] < 0;
		PrevOrigin = H.Origin[c];
		H.Size[c] = Cell;
		H.Origin[c] = Origin;
		H.Version[c] = F.Scene.Version;
		H.NextCascade = (c + 1) % Cascades;
	}
	F.SetCascades();
	if (bReset)
	{
		H.StillLight = 0;
	}

	const auto At = [&](int32 c, const FIntVector& Previous, int32 Value)
	{
		FFumenParameters* P = F.Params();
		P->FumenOrigin = FIntVector4(H.Origin[c].X, H.Origin[c].Y, H.Origin[c].Z, c);
		P->FumenPrevOrigin = FIntVector4(Previous.X, Previous.Y, Previous.Z, Value);
		return P;
	};
	const FIntVector Groups(N / 4);
	const FRDGBufferRef FaceCount = GraphBuilder.RegisterExternalBuffer(H.FaceCount);
	const FRDGBufferRef FaceList = GraphBuilder.RegisterExternalBuffer(H.FaceList);

	if (Rebuild != INDEX_NONE)
	{
		RDG_EVENT_SCOPE(GraphBuilder, "Fumen Voxelize");
		const int32 c = Rebuild;
		FRDGTextureRef Coverage = GraphBuilder.CreateTexture(FRDGTextureDesc::Create3D(FIntVector(N * 5, N, N * 6), PF_R32_SINT, FClearValueBinding::Black, TexCreate_ShaderResource | TexCreate_UAV), TEXT("Fumen.Coverage"));
		FRDGTextureRef Scratch[2];
		for (FRDGTextureRef& Texture : Scratch)
		{
			Texture = GraphBuilder.CreateTexture(FRDGTextureDesc::Create3D(FIntVector(N), PF_R8_UINT, FClearValueBinding::Black, TexCreate_ShaderResource | TexCreate_UAV), TEXT("Fumen.Scratch"));
		}
		FFumenParameters* P = At(c, FIntVector::ZeroValue, 0);
		P->FumenFacesRW = F.UAV(H.Faces);
		P->FumenCoverageRW = GraphBuilder.CreateUAV(Coverage);
		P->FumenDistanceRW = GraphBuilder.CreateUAV(Scratch[0]);
		P->FumenFaceCount = GraphBuilder.CreateUAV(FaceCount);
		F.Add<FFumenClearCS>(TEXT("Clear"), P, Groups);

		const int32 ChunkCount = F.Scene.Chunks.Num();
		for (int32 First = 0; First < ChunkCount; First += 65535) // dispatch size limit
		{
			P = At(c, FIntVector::ZeroValue, 0);
			P->FumenGroupStart = First;
			P->FumenFacesRW = F.UAV(H.Faces);
			P->FumenCoverageRW = GraphBuilder.CreateUAV(Coverage);
			P->FumenDistanceRW = GraphBuilder.CreateUAV(Scratch[0]);
			P->FumenVertices = F.Buffer(F.Scene.VertexBuffer);
			P->FumenIndices = F.Buffer(F.Scene.IndexBuffer);
			P->FumenChunks = F.Buffer(F.Scene.ChunkBuffer);
			P->FumenInstances = F.Buffer(F.Scene.InstanceBuffer);
			P->FumenMaterials = F.Buffer(F.Scene.Materials);
			F.Add<FFumenVoxelizeCS>(TEXT("Voxelize"), P, FIntVector(FMath::Min(65535, ChunkCount - First), 1, 1));
		}
		for (int32 Axis = 0; Axis < 3; Axis++)
		{
			P = At(c, FIntVector::ZeroValue, Axis);
			P->FumenDistanceSource = Scratch[Axis & 1];
			P->FumenDistanceRW = Axis == 2 ? F.UAV(H.Distance) : GraphBuilder.CreateUAV(Scratch[1 - (Axis & 1)]);
			F.Add<FFumenDistanceCS>(TEXT("Distance"), P, Groups);
		}
		P = At(c, PrevOrigin, bReset ? 1 : 0);
		P->FumenFacesRW = F.UAV(H.Faces);
		P->FumenCoverageRW = GraphBuilder.CreateUAV(Coverage);
		P->FumenRadianceOut = F.UAV(H.Radiance);
		P->FumenIndirectRW = F.UAV(H.Indirect);
		P->FumenDistanceRW = F.UAV(H.Distance);
		P->FumenFaceCount = GraphBuilder.CreateUAV(FaceCount);
		P->FumenFaceListRW = GraphBuilder.CreateUAV(FaceList);
		P->FumenInstances = F.Buffer(F.Scene.InstanceBuffer);
		P->FumenMaterials = F.Buffer(F.Scene.Materials);
		F.Add<FFumenListCS>(TEXT("List"), P, Groups);
	}

	F.bWorld = H.IsWorldReady();
	if (!F.bWorld)
	{
		return;
	}
	RDG_EVENT_SCOPE(GraphBuilder, "Fumen Relight");
	F.Common.FumenMisc.Z = 1;
	F.BindSurfaces();
	const TArray<FVector4f> NoLights = { FVector4f(0, 0, 0, 0) };
	FRDGBufferRef Lights = CreateStructuredBuffer(GraphBuilder, TEXT("Fumen.Lights"), H.Lights.IsEmpty() ? NoLights : H.Lights);
	for (int32 c = 0; c < Cascades; c++)
	{
		FFumenParameters* P = At(c, FIntVector::ZeroValue, int32(255 * H.Settled()));
		P->FumenLights = GraphBuilder.CreateSRV(Lights);
		P->FumenFaceList = GraphBuilder.CreateSRV(FaceList);
		P->FumenFaceCountRO = GraphBuilder.CreateSRV(FaceCount);
		P->FumenRadianceRW = F.UAV(H.Radiance);
		P->FumenIndirectRW = F.UAV(H.Indirect);
		F.Add<FFumenLightCS>(TEXT("Light"), P, FIntVector(FMath::DivideAndRoundUp(int32(F.Common.FumenScene.Y), 64), 1, 1));
	}
	F.Common.FumenRadiance = GraphBuilder.RegisterExternalTexture(H.Radiance);
	const int32 Turn = int32(F.Common.FumenMisc.X) % Cascades;
	for (int32 c = 0; c < Cascades; c++)
	{
		if (H.bConesReady && c != Turn)
		{
			continue;
		}
		for (int32 Mip = 0; Mip < 2; Mip++)
		{
			FFumenParameters* P = At(c, FIntVector::ZeroValue, Mip);
			P->FumenConeFine = GraphBuilder.RegisterExternalTexture(H.Cone[1 - Mip]);
			P->FumenConeRW = F.UAV(H.Cone[Mip]);
			F.Add<FFumenConeBuildCS>(TEXT("ConeBuild"), P, FIntVector(((N >> Mip) + 5) / 4));
		}
	}
	H.bConesReady = true;
}

void FFumenViewExtension::PrePostProcessPass_RenderThread(FRDGBuilder& GraphBuilder, const FSceneView& InView, const FPostProcessingInputs& Inputs)
{
	if (!CanRender(InView) || !Inputs.SceneTextures || !Scene)
	{
		return;
	}
	const FViewInfo& View = static_cast<const FViewInfo&>(InView);
	const FScene* RenderScene = View.Family->Scene->GetRenderScene();
	const FSceneTextureUniformParameters* SceneTextures = Inputs.SceneTextures->GetContents();
	FRDGTextureRef SceneColor = SceneTextures->SceneColorTexture;
	if (!RenderScene || !SceneColor || !SceneTextures->SceneDepthTexture || !SceneTextures->GBufferATexture || !SceneTextures->GBufferBTexture || !SceneTextures->GBufferCTexture)
	{
		return;
	}

	RDG_EVENT_SCOPE(GraphBuilder, "Fumen");
	const uint32 FrameNumber = View.Family->FrameNumber;
	FViewHistory& H = Histories.FindOrAdd(View.State->GetViewKey());
	H.LastFrame = FrameNumber;
	for (auto It = Histories.CreateIterator(); It; ++It)
	{
		if (FrameNumber - It->Value.LastFrame > 1000 && FrameNumber > It->Value.LastFrame)
		{
			It.RemoveCurrent(); // closed view
		}
	}
	Scene->Upload(GraphBuilder);
	FFrame F(GraphBuilder, View, *Scene, H);

	// Sky as the engine captured it. Its light is already in the lightmaps when it is static.
	FLinearColor SkyColor = FLinearColor::Black;
	if (const FSkyLightSceneProxy* Sky = bSky && CVarWorld.GetValueOnRenderThread() ? RenderScene->SkyLight : nullptr)
	{
		FRHITexture* Texture = nullptr;
		float Scale = 1.f;
		if (Sky->bRealTimeCaptureEnabled && RenderScene->ConvolvedSkyRenderTargetReadyIndex >= 0)
		{
			Texture = RenderScene->ConvolvedSkyRenderTarget[RenderScene->ConvolvedSkyRenderTargetReadyIndex]->GetRHI();
			Scale = 1.f / View.CachedViewUniformShaderParameters->RealTimeReflectionCapturePreExposure;
		}
		else if (Sky->ProcessedTexture)
		{
			Texture = Sky->ProcessedTexture->TextureRHI;
		}
		if (Texture && !Sky->bHasStaticLighting && Sky->bAffectGlobalIllumination)
		{
			SkyColor = Sky->GetEffectiveLightColor() * Scale;
			F.Common.FumenSky = Texture;
			F.Common.FumenSkyColor = FVector4f(SkyColor.R, SkyColor.G, SkyColor.B, FMath::FloorLog2(Texture->GetDesc().Extent.X));
		}
	}

	// What changed since the last frame?
	TArray<FVector4f> Lights;
	FVector4f Sun[3];
	CollectLights(*RenderScene, View, SkyColor, Lights, Sun);
	const bool bSameLight = H.Lights == Lights && FMemory::Memcmp(H.Sun, Sun, sizeof(Sun)) == 0;
	H.Lights = MoveTemp(Lights);
	FMemory::Memcpy(H.Sun, Sun, sizeof(Sun));
	const FMatrix ViewProjection = View.ViewMatrices.GetWorldToView() * View.ViewMatrices.ComputeProjectionNoAAMatrix();
	H.StillLight = bSameLight ? H.StillLight + 1 : 0;
	H.StillScene = H.SeenVersion == Scene->Version ? H.StillScene + 1 : 0;
	H.StillView = H.ViewProjection.Equals(ViewProjection, 1e-6) ? H.StillView + 1 : 0;
	H.SeenVersion = Scene->Version;
	H.ViewProjection = ViewProjection;

	const bool bHistory = H.GI.Color.IsValid() && H.Reflection.Color.IsValid() && H.Lit.IsValid() && H.GI.Color->GetDesc().Extent == F.TraceSize && !View.bCameraCut;
	F.Common.FumenMisc.Y = bHistory ? 1 : 0;
	F.Common.FumenMisc.W = View.PreExposure / FMath::Max(H.PreExposure, 1e-6f);
	H.PreExposure = View.PreExposure;

	if (CVarWorld.GetValueOnRenderThread())
	{
		UpdateSurfaces(F);
	}
	if (!F.bWorld)
	{
		// Nothing reads these, but they have to be bound.
		FRDGTextureRef Zero = GSystemTextures.GetVolumetricBlackUintDummy(GraphBuilder);
		F.Common.FumenFaces = F.Common.FumenRadiance = F.Common.FumenDistance = Zero;
		F.Common.FumenInstances = F.Common.FumenMaterials = GraphBuilder.CreateSRV(GSystemTextures.GetDefaultStructuredBuffer(GraphBuilder, sizeof(FVector4f)));
	}
	F.Common.FumenCone0 = F.bWorld ? GraphBuilder.RegisterExternalTexture(H.Cone[0]) : GSystemTextures.GetVolumetricBlackDummy(GraphBuilder);
	F.Common.FumenCone1 = F.bWorld ? GraphBuilder.RegisterExternalTexture(H.Cone[1]) : GSystemTextures.GetVolumetricBlackDummy(GraphBuilder);
	F.Common.FumenSceneColor = SceneColor;
	F.Common.FumenDepth = SceneTextures->SceneDepthTexture;
	F.Common.FumenGBufferA = SceneTextures->GBufferATexture;
	F.Common.FumenGBufferB = SceneTextures->GBufferBTexture;
	F.Common.FumenGBufferC = SceneTextures->GBufferCTexture;
	F.Common.FumenVelocity = SceneTextures->GBufferVelocityTexture ? SceneTextures->GBufferVelocityTexture : GSystemTextures.GetBlackDummy(GraphBuilder);

	const float Settled = H.Settled();
	// A few frames cannot average the brightest fires without sparkling; many can, and then the light keeps its full energy.
	F.Common.FumenLimit = FMath::Lerp(16.f, 128.f, Settled);
	F.Common.FumenCrease = CVarAO.GetValueOnRenderThread() > 0 ? 0.f : FMath::Max(CVarContact.GetValueOnRenderThread(), 0.f);
	FRDGTextureRef Geometry2D = F.Screen(TEXT("Fumen.Geometry"));
	F.AddScreen<FFumenPrepareCS>(TEXT("Prepare"), F.Params(), Geometry2D);
	F.Common.FumenGeometry = Geometry2D;
	F.Common.FumenColor = bHistory ? GraphBuilder.RegisterExternalTexture(H.Lit) : SceneColor;

	FRDGTextureRef Traced = F.Screen(TEXT("Fumen.Trace"));
	F.AddScreen<FFumenTraceCS>(TEXT("Trace"), F.Params(), Traced);
	FRDGTextureRef GI = F.Accumulate(TEXT("Temporal"), Traced, H.GI, Settled);
	const float Radius = CVarDenoiseRadius.GetValueOnRenderThread();
	for (int32 i = 0; Radius > 0 && i < FMath::Clamp(CVarDenoisePasses.GetValueOnRenderThread(), 0, 5); i++)
	{
		GI = F.Blur(TEXT("Denoise"), GI, Radius * (1 << i), false);
	}

	FRDGTextureRef Reflection = GI;
	if (F.Common.FumenParams2.W > 0)
	{
		FRDGTextureRef Mirrored = F.Screen(TEXT("Fumen.Reflect"));
		F.AddScreen<FFumenReflectCS>(TEXT("Reflect"), F.Params(), Mirrored);
		Reflection = F.Accumulate(TEXT("ReflectTemporal"), Mirrored, H.Reflection, FMath::Min(Settled, FMath::Max(0.15f, H.StillView / 120.f)));
		Reflection = F.Blur(TEXT("ReflectDenoise"), Reflection, 1.5f, true);
		Reflection = F.Blur(TEXT("ReflectDenoise"), Reflection, 3.f, true);
	}
	else
	{
		GraphBuilder.QueueTextureExtraction(Traced, &H.Reflection.Color); // keeps the history complete
	}

	// Composite into a UAV copy of scene color, then copy the view rect back.
	FRDGTextureDesc OutDesc = SceneColor->Desc;
	OutDesc.Flags |= TexCreate_UAV;
	FRDGTextureRef Output = GraphBuilder.CreateTexture(OutDesc, TEXT("Fumen.Output"));
	FRDGTextureRef Lit = F.Screen(TEXT("Fumen.Lit"));
	FFumenParameters* P = F.Params();
	P->FumenInput = GI;
	P->FumenReflection = Reflection;
	P->FumenOutput = GraphBuilder.CreateUAV(Output);
	P->FumenLit = GraphBuilder.CreateUAV(Lit);
	const FIntRect Rect = View.ViewRect;
	F.Add<FFumenCompositeCS>(TEXT("Composite"), P, FComputeShaderUtils::GetGroupCount(Rect.Size(), 8));
	GraphBuilder.QueueTextureExtraction(Lit, &H.Lit);

	FRHICopyTextureInfo Copy;
	Copy.SourcePosition = FIntVector(Rect.Min.X, Rect.Min.Y, 0);
	Copy.DestPosition = Copy.SourcePosition;
	Copy.Size = FIntVector(Rect.Width(), Rect.Height(), 1);
	AddCopyTexturePass(GraphBuilder, Output, SceneColor, Copy);
}
