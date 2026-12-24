// Fumen against Lumen in a heavy scene, Valhalla or with -palace the palace: four views, GPU time, and error against a path-traced picture.
#include "AssetCompilingManager.h"
#include "Camera/CameraActor.h"
#include "Camera/CameraComponent.h"
#include "Components/DirectionalLightComponent.h"
#include "Components/SkyLightComponent.h"
#include "Components/StaticMeshComponent.h"
#include "Containers/Ticker.h"
#include "Dom/JsonObject.h"
#include "Engine/DirectionalLight.h"
#include "Engine/Engine.h"
#include "Engine/GameViewportClient.h"
#include "Engine/SkyLight.h"
#include "Engine/StaticMesh.h"
#include "Engine/StaticMeshActor.h"
#include "Engine/TextureCube.h"
#include "Engine/World.h"
#include "GameFramework/Pawn.h"
#include "GameFramework/PlayerController.h"
#include "ImageUtils.h"
#include "Kismet/GameplayStatics.h"
#include "Misc/CommandLine.h"
#include "Misc/FileHelper.h"
#include "Misc/Parse.h"
#include "Misc/Paths.h"
#include "Modules/ModuleManager.h"
#include "RHI.h"
#include "Serialization/JsonSerializer.h"
#include "Styling/CoreStyle.h"
#include "UnrealClient.h"
#include "Widgets/Layout/SBorder.h"
#include "Widgets/Text/STextBlock.h"

DEFINE_LOG_CATEGORY_STATIC(LogFumenBenchmark, Log, All);

namespace
{
constexpr int32 Views = 4, Modes = 5, Prepare = 60, Settle = 240, Measure = 100;
constexpr int32 WarmUp = 800; // after a change of mode. Lumen High needs several hundred frames to reach its full brightness.
constexpr int32 ScoreW = 640, ScoreH = 360;
struct FScene { const TCHAR* Name; const TCHAR* Views[Views]; };
const FScene& Scene()
{
	static const FScene Valhalla = { TEXT("Valhalla"), { TEXT("Feast hall"), TEXT("Side aisle"), TEXT("Odin's throne"), TEXT("Dragon beam") } };
	static const FScene Palace = { TEXT("Palace"), { TEXT("Courtyard"), TEXT("Lower gallery"), TEXT("Statues"), TEXT("Upper gallery") } };
	static const bool bPalace = FParse::Param(FCommandLine::Get(), TEXT("palace"));
	return bPalace ? Palace : Valhalla;
}
struct FMode { const TCHAR* Name; FKey Key; int32 Fumen, Lumen, Quality; };
const FMode& Mode(int32 i)
{
	static const FMode List[Modes] = { { TEXT("No GI"), EKeys::O, 0, 0, 3 }, { TEXT("Fumen Fast"), EKeys::F, 1, 0, 3 }, { TEXT("Fumen Ultra"), EKeys::U, 2, 0, 3 }, { TEXT("Lumen High"), EKeys::H, 0, 1, 2 }, { TEXT("Lumen Epic"), EKeys::E, 0, 1, 3 } };
	return List[i];
}
FVector ToUnreal(double x, double y, double z) { return FVector(x, z, y) * 100.; }
}

class FFumenBenchmark : public IModuleInterface
{
	enum class EStage { Start, Prepare, WarmUp, Settle, Measure, Shot, Photo, PhotoShot, Free };
	EStage Stage = EStage::Start;
	int32 Frame = 0, CurrentMode = 0, CurrentView = 0;
	TArray<float> Times;
	float Gpu[Modes][Views] = {}, Error[Modes][Views] = {};
	double Cameras[Views][6] = {}; // eye and target in the scene's own metres, y up
	TArray<FVector3f> Reference[Views];
	TWeakObjectPtr<ACameraActor> Camera;
	TSharedPtr<STextBlock> Text;
	FDelegateHandle Shot;
	bool bShotDone = false, bQuit = false, bPhotos = false;
	int32 Hurry = 1; // -benchhurry=4 waits a quarter of the frames, for quick tests of slow settings. Not for scores.
	int32 Only = -1; // -benchonly=1 runs just that mode, for quick tests
	FTSTicker::FDelegateHandle Ticker;

	static FString References() { return FPaths::ProjectDir() / TEXT("Reference") / Scene().Name; }
	static UWorld* World()
	{
		for (const FWorldContext& C : GEngine->GetWorldContexts())
			if (C.WorldType == EWorldType::Game && C.World() && C.World()->HasBegunPlay()) return C.World();
		return nullptr;
	}

	virtual void StartupModule() override
	{
		if (!FApp::IsGame()) return;
		bQuit = FParse::Param(FCommandLine::Get(), TEXT("benchquit"));
		bPhotos = FParse::Param(FCommandLine::Get(), TEXT("benchphotos")); // also saves every view with film colors and glow, in Results/<scene>/Photos
		 FParse::Value(FCommandLine::Get(), TEXT("benchonly="), Only); FParse::Value(FCommandLine::Get(), TEXT("benchhurry="), Hurry); Hurry = FMath::Max(Hurry, 1); if (Only >= Modes) Only = -1;
		Ticker = FTSTicker::GetCoreTicker().AddTicker(FTickerDelegate::CreateRaw(this, &FFumenBenchmark::Tick));
	}
	virtual void ShutdownModule() override { FTSTicker::RemoveTicker(Ticker); }

	bool BuildScene(UWorld* W)
	{
		FString Json; TSharedPtr<FJsonObject> Layout;
		if (!FFileHelper::LoadFileToString(Json, *(References() / TEXT("layout.json"))) || !FJsonSerializer::Deserialize(TJsonReaderFactory<>::Create(Json), Layout)) return false;
		const TArray<TSharedPtr<FJsonValue>>& Eyes = Layout->GetArrayField(TEXT("cameras")); if (Eyes.Num() != Views) return false;
		for (int32 v = 0; v < Views; v++) for (int32 k = 0; k < 6; k++) Cameras[v][k] = Eyes[v]->AsArray()[k / 3]->AsArray()[k % 3]->AsNumber();
		// -benchlight=sun, sky or fire keeps only that light, to find out which one is wrong. The score still uses the normal picture.
		FString Light; const bool bAll = !FParse::Value(FCommandLine::Get(), TEXT("benchlight="), Light);
		for (const TSharedPtr<FJsonValue>& Value : Layout->GetArrayField(TEXT("items")))
		{
			const TArray<TSharedPtr<FJsonValue>>& I = Value->AsArray(); const FString Part = I[0]->AsString(), Skin = I[1]->AsString();
			if (!bAll && Light != TEXT("fire") && (Skin == TEXT("fire") || Skin == TEXT("coal"))) continue;
			UStaticMesh* Mesh = LoadObject<UStaticMesh>(nullptr, *FString::Printf(TEXT("/Game/%s/%s/StaticMeshes/%s.%s"), Scene().Name, *Part, *Part, *Part));
			UMaterialInterface* Material = LoadObject<UMaterialInterface>(nullptr, *FString::Printf(TEXT("/Game/%s/M_%s.M_%s"), Scene().Name, *Skin, *Skin));
			if (!Mesh || !Material) return false;
			AStaticMeshActor* A = W->SpawnActor<AStaticMeshActor>(ToUnreal(I[2]->AsNumber(), I[3]->AsNumber(), I[4]->AsNumber()), FRotator(0, -I[5]->AsNumber(), 0));
			UStaticMeshComponent* M = A->GetStaticMeshComponent(); M->SetMobility(EComponentMobility::Movable); M->SetStaticMesh(Mesh);
			for (int32 k = 0; k < Mesh->GetStaticMaterials().Num(); k++) M->SetMaterial(k, Material);
		}
		AStaticMeshActor* Dome = W->SpawnActor<AStaticMeshActor>(); UStaticMeshComponent* M = Dome->GetStaticMeshComponent(); M->SetMobility(EComponentMobility::Movable);
		M->SetStaticMesh(LoadObject<UStaticMesh>(nullptr, TEXT("/Engine/BasicShapes/Sphere.Sphere"))); M->SetMaterial(0, LoadObject<UMaterialInterface>(nullptr, TEXT("/Game/Palace/M_sky.M_sky")));
		Dome->SetActorScale3D(FVector(4000)); M->SetCastShadow(false); M->bAffectDistanceFieldLighting = false; M->SetVisibleInRayTracing(false);

		ADirectionalLight* Sun = W->SpawnActor<ADirectionalLight>(); UDirectionalLightComponent* L = CastChecked<UDirectionalLightComponent>(Sun->GetLightComponent());
		L->SetMobility(EComponentMobility::Movable); L->SetIntensity(bAll || Light == TEXT("sun") ? 4.f * PI : 0.f); L->SetLightSourceAngle(.53f); L->SetAtmosphereSunLight(false); Sun->SetActorRotation(FVector(-.289, -.544, -.788).Rotation());
		USkyLightComponent* Sky = W->SpawnActor<ASkyLight>()->GetLightComponent(); Sky->SetMobility(EComponentMobility::Movable); Sky->bLowerHemisphereIsBlack = false; Sky->SetIntensity(bAll || Light == TEXT("sky") ? 1.f : 0.f);
		Sky->SourceType = SLS_SpecifiedCubemap; Sky->SetCubemap(LoadObject<UTextureCube>(nullptr, TEXT("/Game/Palace/skycube.skycube"))); Sky->MarkRenderStateDirty(); Sky->RecaptureSky();

		Camera = W->SpawnActor<ACameraActor>(); UCameraComponent* C = Camera->GetCameraComponent(); C->bConstrainAspectRatio = false; C->SetFieldOfView(107.51f); // 75 degrees vertical at 16:9
		FPostProcessSettings& P = C->PostProcessSettings; // colors as rendered, like the reference
		P.bOverride_AutoExposureMethod = true; P.AutoExposureMethod = AEM_Manual; P.bOverride_AutoExposureApplyPhysicalCameraExposure = true; P.AutoExposureApplyPhysicalCameraExposure = false;
		P.bOverride_AutoExposureBias = true; P.AutoExposureBias = 0; P.bOverride_BloomIntensity = true; P.BloomIntensity = 0; P.bOverride_VignetteIntensity = true; P.VignetteIntensity = 0;
		P.bOverride_ExpandGamut = true; P.ExpandGamut = 0; P.bOverride_BlueCorrection = true; P.BlueCorrection = 0;
		if (APawn* Pawn = UGameplayStatics::GetPlayerPawn(W, 0)) Pawn->SetActorHiddenInGame(true);
		UGameplayStatics::GetPlayerController(W, 0)->SetViewTarget(Camera.Get());

		for (int32 v = 0; v < Views; v++)
		{
			FImage Image; if (!FImageUtils::LoadImage(*(References() / FString::Printf(TEXT("view_%d.png"), v + 1)), Image)) return false;
			Image.ChangeFormat(ERawImageFormat::BGRA8, EGammaSpace::sRGB); if (Image.SizeX != ScoreW || Image.SizeY != ScoreH) return false;
			Reference[v] = Shrink(Image.SizeX, Image.SizeY, Image.AsBGRA8());
		}
		return true;
	}

	// Box average to 640x360, then to linear light.
	static TArray<FVector3f> Shrink(int32 W, int32 H, TArrayView64<const FColor> Pixels)
	{
		TArray<FVector3f> Out; Out.SetNumUninitialized(ScoreW * ScoreH); const int32 S = W / ScoreW;
		auto Linear = [](float c) { return c < .04045f ? c / 12.92f : FMath::Pow((c + .055f) / 1.055f, 2.4f); };
		for (int32 y = 0; y < ScoreH; y++) for (int32 x = 0; x < ScoreW; x++)
		{
			FVector3f Sum(0.f); for (int32 j = 0; j < S; j++) for (int32 i = 0; i < S; i++) { const FColor& c = Pixels[int64(y * S + j) * W + x * S + i]; Sum += FVector3f(c.R, c.G, c.B); }
			Sum /= 255.f * S * S; Out[y * ScoreW + x] = FVector3f(Linear(Sum.X), Linear(Sum.Y), Linear(Sum.Z));
		}
		return Out;
	}

	// Mean difference in the shade: direct sun and sky are left out, they are the same for everyone.
	float Score(int32 v, const TArray<FVector3f>& Picture) const
	{
		const FVector Eye(Cameras[v][0], Cameras[v][1], Cameras[v][2]), Target(Cameras[v][3], Cameras[v][4], Cameras[v][5]);
		const FVector F = (Target - Eye).GetSafeNormal(), R = FVector::CrossProduct(F, FVector(0, 1, 0)).GetSafeNormal(), U = FVector::CrossProduct(R, F); const double T = FMath::Tan(FMath::DegreesToRadians(37.5));
		double Sum = 0; int64 Count = 0;
		for (int32 y = 0; y < ScoreH; y++) for (int32 x = 0; x < ScoreW; x++)
		{
			const FVector3f& A = Reference[v][y * ScoreW + x]; if (A.GetMax() >= .35f) continue;
			const FVector D = F + R * (((x + .5) / 320 - 1) * T * 16 / 9) + U * ((1 - (y + .5) / 180) * T); const double Up = D.GetSafeNormal().Y;
			const FVector Middle(.1467, .1679, .2063), End = Up > 0 ? FVector(.1624, .2130, .3001) : FVector(.0348, .0264, .0179), Sky = Middle + (End - Middle) * (Up * Up);
			if ((FVector(A) - Sky).GetAbsMax() < .012) continue;
			const FVector3f E = (Picture[y * ScoreW + x] - A).GetAbs(); Sum += E.X + E.Y + E.Z; Count += 3;
		}
		return Count ? float(Sum / Count) : 0.f;
	}

	void Run(const TCHAR* Command) { GEngine->Exec(World(), Command); }
	void SetMode(int32 i)
	{
		CurrentMode = i; const FMode& M = Mode(i);
		Run(*FString::Printf(TEXT("sg.GlobalIlluminationQuality %d"), M.Quality)); Run(*FString::Printf(TEXT("sg.ReflectionQuality %d"), M.Quality));
		Run(*FString::Printf(TEXT("r.DynamicGlobalIlluminationMethod %d"), M.Lumen)); Run(*FString::Printf(TEXT("r.ReflectionMethod %d"), M.Lumen)); Run(*FString::Printf(TEXT("r.Fumen %d"), M.Fumen)); // 1 fast, 2 ultra
	}
	void SetView(int32 v)
	{
		CurrentView = v; const double* C = Cameras[v]; const FVector Eye = ToUnreal(C[0], C[1], C[2]);
		Camera->SetActorLocationAndRotation(Eye, (ToUnreal(C[3], C[4], C[5]) - Eye).Rotation());
	}
	void Go(EStage Next) { Stage = Next; Frame = 0; }
	void Say(const FString& S) { Text->SetText(FText::FromString(S)); }

	void ShowTexts()
	{
		GEngine->GameViewport->AddViewportWidgetContent(SNew(SBorder).HAlign(HAlign_Left).VAlign(VAlign_Top).BorderImage(FCoreStyle::Get().GetBrush("NoBorder")).Padding(20)
			[ SNew(SBorder).BorderImage(FCoreStyle::Get().GetBrush("WhiteBrush")).BorderBackgroundColor(FLinearColor(0, 0, 0, .75f)).Padding(16)
				[ SAssignNew(Text, STextBlock).Font(FCoreStyle::GetDefaultFontStyle("Mono", 14)).ColorAndOpacity(FLinearColor::White) ] ], 100);
	}
	// Film look for the photos. The score always uses the plain picture.
	void SetFilm(bool bOn)
	{
		Run(bOn ? TEXT("ShowFlag.ToneCurve 1") : TEXT("ShowFlag.ToneCurve 0"));
		FPostProcessSettings& P = Camera->GetCameraComponent()->PostProcessSettings; P.BloomIntensity = bOn ? .675f : 0.f; P.AutoExposureBias = bOn ? 1.14f : 0.f;
	}
	void TakeShot(bool bPhoto = false)
	{
		bShotDone = false;
		Shot = UGameViewportClient::OnScreenshotCaptured().AddLambda([this, bPhoto](int32 W, int32 H, const TArray<FColor>& Pixels)
		{
			UGameViewportClient::OnScreenshotCaptured().Remove(Shot);
			if (bPhoto) {}
			else if (W == ScoreW * 3 && H == ScoreH * 3) Error[CurrentMode][CurrentView] = Score(CurrentView, Shrink(W, H, Pixels));
			else UE_LOG(LogFumenBenchmark, Error, TEXT("The picture is %d x %d, not 1920 x 1080, so it has no error score."), W, H);
			TArray<FColor> Opaque = Pixels; for (FColor& c : Opaque) c.A = 255;
			TArray64<uint8> Png; FImageUtils::PNGCompressImageArray(W, H, Opaque, Png);
			FFileHelper::SaveArrayToFile(Png, *(Results() / (bPhoto ? TEXT("Photos") : TEXT("")) / FString::Printf(TEXT("%s, %s.png"), Scene().Views[CurrentView], Mode(CurrentMode).Name)));
			bShotDone = true;
		});
		FScreenshotRequest::RequestScreenshot(TEXT("unused"), false, false);
	}
	static FString Results() { return FPaths::ProjectSavedDir() / TEXT("Results") / Scene().Name; }

	FString Table() const
	{
		auto Row = [](FString Name, const float* V, bool bError)
		{
			FString S = FString::Printf(TEXT("%-16s"), *Name); float Sum = 0;
			for (int32 v = 0; v < Views; v++) { S += FString::Printf(TEXT("%15s"), V[v] > 0 ? *(bError ? FString::Printf(TEXT("%.3f"), V[v]) : FString::Printf(TEXT("%.1f"), V[v])) : TEXT("-")); Sum += V[v]; }
			return S + FString::Printf(TEXT("%12s\n"), *(bError ? FString::Printf(TEXT("%.3f"), Sum / Views) : FString::Printf(TEXT("%.1f"), Sum / Views)));
		};
		FString Head = FString::Printf(TEXT("%-16s"), TEXT("")); for (const TCHAR* N : Scene().Views) Head += FString::Printf(TEXT("%15s"), N); Head += FString::Printf(TEXT("%12s\n"), TEXT("Average"));
		FString S = FString::Printf(TEXT("%s, %s, 1920 x 1080\n\nError against the path-traced picture, lower is better\n%s"), Scene().Name, *GRHIAdapterName, *Head);
		for (int32 m = 0; m < Modes; m++) S += Row(Mode(m).Name, Error[m], true);
		S += FString::Printf(TEXT("\nGPU time per frame in ms, lower is better\n%s"), *Head);
		for (int32 m = 0; m < Modes; m++) S += Row(Mode(m).Name, Gpu[m], false);
		return S;
	}
	void Finish()
	{
		FString Csv = TEXT("view,mode,error,gpu_ms\n");
		for (int32 v = 0; v < Views; v++) for (int32 m = 0; m < Modes; m++) Csv += FString::Printf(TEXT("%s,%s,%.4f,%.2f\n"), Scene().Views[v], Mode(m).Name, Error[m][v], Gpu[m][v]);
		FFileHelper::SaveStringToFile(Csv, *(Results() / TEXT("results.csv")));
		UE_LOG(LogFumenBenchmark, Display, TEXT("Finished\n%s"), *Table());
		Run(TEXT("r.VSync 1")); SetMode(1); SetView(0); Go(EStage::Free); Say(Table() + FreeKeys());
	}
	static FString FreeKeys() { return FString::Printf(TEXT("\nPictures and results.csv are in Saved/Results/%s."), Scene().Name) + TEXT("\n1 to 4 view   F Fumen Fast   U Fumen Ultra   H Lumen High   E Lumen Epic   O no GI   Tab table   B run again   Esc quit"); }
	void Begin()
	{
		Run(TEXT("r.VSync 0")); Run(TEXT("t.MaxFPS 0")); Run(TEXT("r.ScreenPercentage 100")); Run(TEXT("ShowFlag.ToneCurve 0"));
		SetMode(FMath::Max(Only, 0)); SetView(0); Go(EStage::Prepare);
	}

	void Next()
	{
		if (CurrentView + 1 < Views) { SetView(CurrentView + 1); Go(EStage::Settle); }
		else if (Only < 0 && CurrentMode + 1 < Modes) { SetMode(CurrentMode + 1); SetView(0); Go(EStage::WarmUp); }
		else Finish();
	}

	bool Tick(float)
	{
		UWorld* W = World(); APlayerController* Player = W ? UGameplayStatics::GetPlayerController(W, 0) : nullptr;
		if (!Player || !GEngine->GameViewport) return true;
		if (Stage != EStage::Start && Player->WasInputKeyJustPressed(EKeys::Escape)) { FPlatformMisc::RequestExit(false); return false; }
		Frame++;
		const FString Label = FString::Printf(TEXT("%s, %s   (%d of %d)   Esc quit"), Mode(CurrentMode).Name, Scene().Views[CurrentView], CurrentMode * Views + CurrentView + 1, Modes * Views);
		switch (Stage)
		{
		case EStage::Start:
			ShowTexts();
			if (!BuildScene(W)) { Say(TEXT("The scene files are missing. Copy the whole demo/unreal folder again.")); UE_LOG(LogFumenBenchmark, Error, TEXT("Scene files missing")); return false; }
			Begin(); break;
		case EStage::Prepare: // show every mode once so its shaders are ready before anything is timed
		{
#if WITH_EDITOR
			const int32 Left = FAssetCompilingManager::Get().GetNumRemainingAssets();
#else
			const int32 Left = 0;
#endif
			Say(FString::Printf(TEXT("Preparing %s   %s"), Mode(CurrentMode).Name, Left ? *FString::Printf(TEXT("%d shaders and models left, only the first time"), Left) : TEXT("")));
			if (Left) Frame = 0;
			else if (Frame > Prepare) { if (Only < 0 && CurrentMode + 1 < Modes) { SetMode(CurrentMode + 1); Frame = 0; } else { SetMode(FMath::Max(Only, 0)); SetView(0); Go(EStage::WarmUp); } }
			break;
		}
		case EStage::WarmUp: Say(Label); if (Frame > WarmUp / Hurry) Go(EStage::Settle); break;
		case EStage::Settle: if (Frame == 1) Say(Label); if (Frame > Settle / Hurry) { Times.Reset(); Go(EStage::Measure); } break;
		case EStage::Measure:
			Times.Add(FPlatformTime::ToMilliseconds(RHIGetGPUFrameCycles()));
			if (Frame >= Measure / Hurry) { Times.Sort(); Gpu[CurrentMode][CurrentView] = Times[Times.Num() / 2]; TakeShot(); Go(EStage::Shot); }
			break;
		case EStage::Shot:
			if (!bShotDone) break;
			if (bPhotos) { SetFilm(true); Go(EStage::Photo); break; }
			Next(); break;
		case EStage::Photo: if (Frame > 40) { TakeShot(true); Go(EStage::PhotoShot); } break;
		case EStage::PhotoShot: if (bShotDone) { SetFilm(false); Next(); } break;
		case EStage::Free:
		{
			static const FKey Numbers[Views] = { EKeys::One, EKeys::Two, EKeys::Three, EKeys::Four };
			bool bChanged = false;
			if (Frame == 5) FScreenshotRequest::RequestScreenshot(FPaths::ConvertRelativePathToFull(Results() / TEXT("Table.png")), true, false);
			if (Frame == 30 && bQuit) FPlatformMisc::RequestExit(false);
			for (int32 v = 0; v < Views; v++) if (Player->WasInputKeyJustPressed(Numbers[v])) { SetView(v); bChanged = true; }
			for (int32 m = 0; m < Modes; m++) if (Player->WasInputKeyJustPressed(Mode(m).Key)) { SetMode(m); bChanged = true; }
			if (bChanged) Say(FString::Printf(TEXT("%s, %s\nerror %.3f, GPU %.1f ms\n"), Mode(CurrentMode).Name, Scene().Views[CurrentView], Error[CurrentMode][CurrentView], Gpu[CurrentMode][CurrentView]) + TEXT("Tab table"));
			if (Player->WasInputKeyJustPressed(EKeys::Tab)) Say(Table() + FreeKeys());
			if (Player->WasInputKeyJustPressed(EKeys::B)) Begin();
			break;
		}
		}
		return true;
	}
};

IMPLEMENT_MODULE(FFumenBenchmark, FumenBenchmark)
