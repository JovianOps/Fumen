#include "FumenGeometry.h"

#include "Components/InstancedStaticMeshComponent.h"
#include "Components/StaticMeshComponent.h"
#include "Engine/StaticMesh.h"
#include "Engine/World.h"
#include "MaterialShared.h"
#include "Materials/MaterialInterface.h"
#include "RHIGPUReadback.h"
#include "RenderGraphBuilder.h"
#include "RenderGraphUtils.h"
#include "RenderingThread.h"
#include "StaticMeshResources.h"
#include "UObject/UObjectIterator.h"

DEFINE_LOG_CATEGORY_STATIC(LogFumen, Log, All);

static constexpr int32 ScanInterval = 60;       // frames
static constexpr int32 MaxMeshTriangles = 50000; // voxels do not need more; a coarser LOD is used when there is one
static constexpr float SkyDomeRadius = 50000.f;  // unlit things at least this big are backdrops, not surfaces

void FFumenSceneData::AppendMesh(FRHICommandListImmediate& RHICmdList, const FStaticMeshLODResources& LOD)
{
	const FPositionVertexBuffer& Positions = LOD.VertexBuffers.PositionVertexBuffer;
	const int32 NumVertices = Positions.GetNumVertices();
	const int32 NumIndices = LOD.IndexBuffer.GetNumIndices();
	const uint32 BaseVertex = Vertices.Num();
	const int32 FirstIndex = Indices.Num();
	Vertices.AddZeroed(NumVertices);
	Indices.AddZeroed(NumIndices); // zeros are empty triangles, in case the mesh cannot be read
	bMeshesDirty = true;

	// Packaged games keep meshes only on the GPU. Reading one back stalls once, when it first appears.
	const void* Source = Positions.GetVertexData();
	FRHIBuffer* Locked = nullptr;
	if (!Source && Positions.VertexBufferRHI)
	{
		Locked = Positions.VertexBufferRHI;
		Source = RHICmdList.LockBuffer(Locked, 0, NumVertices * sizeof(FVector3f), RLM_ReadOnly);
	}
	if (!Source)
	{
		return;
	}
	FMemory::Memcpy(&Vertices[BaseVertex], Source, NumVertices * sizeof(FVector3f));
	if (Locked)
	{
		RHICmdList.UnlockBuffer(Locked);
	}

	if (LOD.IndexBuffer.GetIndexDataSize() > 0)
	{
		const FIndexArrayView View = LOD.IndexBuffer.GetArrayView();
		for (int32 i = 0; i < NumIndices; i++)
		{
			Indices[FirstIndex + i] = View[i] + BaseVertex;
		}
	}
	else if (FRHIBuffer* Buffer = LOD.IndexBuffer.IndexBufferRHI)
	{
		const bool b32 = Buffer->GetStride() == sizeof(uint32);
		const void* Raw = RHICmdList.LockBuffer(Buffer, 0, NumIndices * Buffer->GetStride(), RLM_ReadOnly);
		for (int32 i = 0; i < NumIndices; i++)
		{
			Indices[FirstIndex + i] = (b32 ? static_cast<const uint32*>(Raw)[i] : static_cast<const uint16*>(Raw)[i]) + BaseVertex;
		}
		RHICmdList.UnlockBuffer(Buffer);
	}
}

void FFumenSceneData::Upload(FRDGBuilder& GraphBuilder)
{
	if (!Materials)
	{
		FRDGBufferRef Buffer = GraphBuilder.CreateBuffer(FRDGBufferDesc::CreateStructuredDesc(sizeof(FVector4f), FFumenGeometry::MaxMaterials * 2), TEXT("Fumen.Materials"));
		AddClearUAVFloatPass(GraphBuilder, GraphBuilder.CreateUAV(Buffer), 0.f);
		Materials = GraphBuilder.ConvertToExternalBuffer(Buffer);
		Buffer = GraphBuilder.CreateBuffer(FRDGBufferDesc::CreateStructuredDesc(sizeof(uint32), FFumenGeometry::MaxMaterials * 8), TEXT("Fumen.Seen"));
		AddClearUAVPass(GraphBuilder, GraphBuilder.CreateUAV(Buffer), 0u);
		Seen = GraphBuilder.ConvertToExternalBuffer(Buffer);
	}
	if (bMeshesDirty)
	{
		VertexBuffer = GraphBuilder.ConvertToExternalBuffer(CreateStructuredBuffer(GraphBuilder, TEXT("Fumen.Vertices"), Vertices));
		IndexBuffer = GraphBuilder.ConvertToExternalBuffer(CreateStructuredBuffer(GraphBuilder, TEXT("Fumen.Indices"), Indices));
	}
	if (bInstancesDirty)
	{
		InstanceBuffer = GraphBuilder.ConvertToExternalBuffer(CreateStructuredBuffer(GraphBuilder, TEXT("Fumen.Instances"), Instances));
	}
	if (bChunksDirty)
	{
		ChunkBuffer = GraphBuilder.ConvertToExternalBuffer(CreateStructuredBuffer(GraphBuilder, TEXT("Fumen.Chunks"), Chunks));
	}
	bMeshesDirty = bInstancesDirty = bChunksDirty = false;
}

FFumenSceneData::FFumenSceneData() = default;
FFumenSceneData::~FFumenSceneData() = default;

void FFumenSceneData::WatchLamps(FRDGBuilder& GraphBuilder)
{
	const uint32 Size = FFumenGeometry::MaxMaterials * 2 * sizeof(FVector4f);
	if (!LampReadback)
	{
		LampReadback = MakeUnique<FRHIGPUBufferReadback>(TEXT("Fumen.LampReadback"));
		LampBrightness.Init(0.f, FFumenGeometry::MaxMaterials);
	}
	if (!bReadingLamps)
	{
		AddEnqueueCopyPass(GraphBuilder, LampReadback.Get(), GraphBuilder.RegisterExternalBuffer(Materials), Size);
		bReadingLamps = true;
		return;
	}
	if (!LampReadback->IsReady())
	{
		return;
	}
	bReadingLamps = false;
	bool bChanged = false;
	if (const FVector4f* Learned = static_cast<const FVector4f*>(LampReadback->Lock(Size)))
	{
		for (int32 i = 0; i < FFumenGeometry::MaxMaterials; i++)
		{
			const FVector4f& Glow = Learned[i * 2 + 1];
			const float Now = (Glow.X + Glow.Y + Glow.Z) / 3.f;
			float& Built = LampBrightness[i];
			if (FMath::Max(Now, Built) > 0.02f && (Now > Built * 1.5f || Built > Now * 1.5f))
			{
				Built = Now;
				bChanged = true;
			}
		}
	}
	LampReadback->Unlock();
	Version += bChanged ? 1 : 0;
}

void FFumenSceneData::Release()
{
	LampReadback.Reset();
	bReadingLamps = false;
	VertexBuffer = IndexBuffer = InstanceBuffer = ChunkBuffer = Materials = Seen = nullptr;
}

void FFumenGeometry::Update(UWorld* World, int32 MaxTriangles)
{
	if (LastFrame == GFrameCounter)
	{
		return; // another view of the same world came first
	}
	LastFrame = GFrameCounter;
	if (GFrameCounter >= NextScan)
	{
		NextScan = GFrameCounter + ScanInterval;
		Scan(World, MaxTriangles);
	}
	else
	{
		for (auto& Pair : Entries)
		{
			FEntry& Entry = Pair.Value;
			if (!Entry.bMovable || Entry.Slots.IsEmpty())
			{
				continue;
			}
			UStaticMeshComponent* Component = Entry.Component.Get();
			if (!Component || !Component->IsRegistered() || !Component->IsVisible())
			{
				Unregister(Entry);
			}
			else if (!Entry.Transform.Equals(Component->GetComponentTransform(), 0.0))
			{
				Write(Entry, *Component);
			}
		}
	}
	Send();
}

void FFumenGeometry::Scan(UWorld* World, int32 MaxTriangles)
{
	ScanId++;
	for (TObjectIterator<UStaticMeshComponent> It; It; ++It)
	{
		UStaticMeshComponent* Component = *It;
		if (Component->GetWorld() != World || !Component->IsRegistered() || !Component->IsVisible() || !Component->bAffectDynamicIndirectLighting || !Component->GetStaticMesh())
		{
			continue;
		}
		const AActor* Owner = Component->GetOwner();
		if (World->IsGameWorld() && (Component->bHiddenInGame || (Owner && Owner->IsHidden())))
		{
			continue;
		}
		FEntry& Entry = Entries.FindOrAdd(Component);
		Entry.Scan = ScanId;
		const UInstancedStaticMeshComponent* Instanced = Cast<UInstancedStaticMeshComponent>(Component);
		const int32 Count = Instanced ? Instanced->GetInstanceCount() : 1;
		if (Entry.Mesh != TObjectKey<UStaticMesh>(Component->GetStaticMesh()) || Entry.Instances != Count || Entry.Slots.IsEmpty())
		{
			Unregister(Entry);
			Entry.Component = Component;
			Entry.Mesh = Component->GetStaticMesh();
			Entry.Instances = Count;
			Entry.bMovable = Component->Mobility == EComponentMobility::Movable;
			Register(Entry, *Component, MaxTriangles);
		}
		Write(Entry, *Component);
	}
	for (auto It = Entries.CreateIterator(); It; ++It)
	{
		if (It->Value.Scan != ScanId)
		{
			Unregister(It->Value);
			It.RemoveCurrent();
		}
	}
}

const FFumenGeometry::FMesh* FFumenGeometry::FindOrAddMesh(UStaticMesh& Mesh)
{
	if (const FMesh* Known = Meshes.Find(&Mesh))
	{
		return Known;
	}
	const FStaticMeshRenderData* RenderData = Mesh.IsCompiling() ? nullptr : Mesh.GetRenderData();
	if (!RenderData || !RenderData->IsInitialized() || RenderData->LODResources.IsEmpty())
	{
		return nullptr; // still loading; the next scan tries again
	}
	int32 Index = RenderData->GetCurrentFirstLODIdx(0);
	while (Index + 1 < RenderData->LODResources.Num() && RenderData->LODResources[Index].GetNumTriangles() > MaxMeshTriangles)
	{
		Index++;
	}
	const FStaticMeshLODResources& LOD = RenderData->LODResources[Index];
	FMesh& Result = Meshes.Add(&Mesh);
	for (const FStaticMeshSection& Section : LOD.Sections)
	{
		Result.Sections.Add({ IndexCount + int32(Section.FirstIndex), int32(Section.NumTriangles), Section.MaterialIndex });
	}
	VertexCount += LOD.GetNumVertices();
	IndexCount += LOD.IndexBuffer.GetNumIndices();
	NewMeshes.Add(&LOD);
	return &Result;
}

void FFumenGeometry::Register(FEntry& Entry, UStaticMeshComponent& Component, int32 MaxTriangles)
{
	const FMesh* Mesh = FindOrAddMesh(*Component.GetStaticMesh());
	if (!Mesh)
	{
		return;
	}
	for (int32 s = 0; s < Mesh->Sections.Num(); s++)
	{
		const FSection& Section = Mesh->Sections[s];
		const UMaterialInterface* Material = Component.GetMaterial(Section.Material);
		if (Section.Triangles == 0 || (Material && IsTranslucentBlendMode(Material->GetBlendMode())))
		{
			continue;
		}
		if (Material && Material->GetShadingModels().IsUnlit() && Component.Bounds.SphereRadius > SkyDomeRadius)
		{
			continue;
		}
		for (int32 i = 0; i < Entry.Instances; i++)
		{
			if (Triangles + Section.Triangles > MaxTriangles || (FreeSlots.IsEmpty() && Instances.Num() / Stride >= MaxInstances))
			{
				if (!bWarned)
				{
					UE_LOG(LogFumen, Warning, TEXT("Scene exceeds r.Fumen.MaxTriangles (%d) or %d surfaces; the rest is skipped."), MaxTriangles, MaxInstances);
				}
				bWarned = true;
				return;
			}
			int32 Slot;
			if (FreeSlots.IsEmpty())
			{
				Slot = Instances.Num() / Stride;
				Instances.AddZeroed(Stride);
			}
			else
			{
				Slot = FreeSlots.Pop(EAllowShrinking::No);
			}
			Triangles += Section.Triangles;
			Entry.Slots.Add({ Slot, s, i });
			bStructureChanged = true;
		}
	}
}

void FFumenGeometry::Unregister(FEntry& Entry)
{
	if (Entry.Slots.IsEmpty())
	{
		return;
	}
	const FMesh& Mesh = Meshes.FindChecked(Entry.Mesh);
	for (const FSlot& Slot : Entry.Slots)
	{
		Triangles -= Mesh.Sections[Slot.Section].Triangles;
		FreeSlots.Add(Slot.Slot);
	}
	Entry.Slots.Reset();
	bStructureChanged = true;
}

void FFumenGeometry::Write(FEntry& Entry, UStaticMeshComponent& Component)
{
	if (Entry.Slots.IsEmpty())
	{
		return;
	}
	Entry.Transform = Component.GetComponentTransform();
	const FMesh& Mesh = Meshes.FindChecked(Entry.Mesh);
	const UInstancedStaticMeshComponent* Instanced = Cast<UInstancedStaticMeshComponent>(&Component);
	FVector4f Material(0, 0, 0, 1);
	int32 MaterialSection = INDEX_NONE;
	for (const FSlot& Slot : Entry.Slots)
	{
		if (Slot.Section != MaterialSection)
		{
			MaterialSection = Slot.Section;
			Material = MaterialData(Component.GetMaterial(Mesh.Sections[Slot.Section].Material));
		}
		FTransform Transform = Entry.Transform;
		if (Instanced)
		{
			Instanced->GetInstanceTransform(Slot.Instance, Transform, true);
		}
		const FMatrix M = Transform.ToMatrixWithScale();
		FVector4f Rows[Stride];
		for (int32 r = 0; r < 3; r++)
		{
			Rows[r] = FVector4f(M.M[0][r], M.M[1][r], M.M[2][r], M.M[3][r]);
		}
		// Unreal's front faces wind the other way, so ordinary transforms swap two corners and mirrored ones do not.
		Rows[3] = Material;
		Rows[3].W *= M.Determinant() < 0 ? 1.f : -1.f;
		FVector4f* Old = &Instances[Slot.Slot * Stride];
		if (FMemory::Memcmp(Old, Rows, sizeof(Rows)) == 0)
		{
			continue;
		}
		bVoxelsChanged |= FMemory::Memcmp(Old, Rows, 3 * sizeof(FVector4f)) != 0;
		FMemory::Memcpy(Old, Rows, sizeof(Rows));
		bInstancesChanged = true;
	}
}

// A first guess of the color, until the camera has seen the material. The id changes with the guess, so a
// recolored material is measured again.
FVector4f FFumenGeometry::MaterialData(const UMaterialInterface* Material)
{
	static const FName Names[] = { TEXT("BaseColor"), TEXT("Base Color"), TEXT("Color"), TEXT("Albedo"), TEXT("Tint"), TEXT("DiffuseColor") };
	FLinearColor Albedo(0.4f, 0.4f, 0.4f);
	bool bTwoSided = false;
	if (Material)
	{
		bTwoSided = Material->IsTwoSided();
		for (const FName& Name : Names)
		{
			FLinearColor Value;
			if (Material->GetVectorParameterValue(FHashedMaterialParameterInfo(Name), Value))
			{
				Albedo = Value.GetClamped();
				break;
			}
		}
	}
	if (Material && Material->GetShadingModels().IsUnlit())
	{
		Albedo = FLinearColor::Black;
	}
	const TPair<TObjectKey<UMaterialInterface>, FColor> Key(Material, Albedo.ToFColor(false));
	const int32* Known = Materials.Find(Key);
	const int32 Id = Known ? *Known : Materials.Add(Key, FMath::Min(Materials.Num(), MaxMaterials - 1));
	return FVector4f(Albedo.R, Albedo.G, Albedo.B, 1 + Id * 2 + (bTwoSided ? 1 : 0));
}

void FFumenGeometry::Send()
{
	if (!bStructureChanged && !bInstancesChanged && NewMeshes.IsEmpty())
	{
		return;
	}
	TArray<FIntVector4> Chunks;
	if (bStructureChanged)
	{
		Chunks.Reserve(Triangles / ChunkTriangles + Instances.Num() / Stride);
		for (const auto& Pair : Entries)
		{
			for (const FSlot& Slot : Pair.Value.Slots)
			{
				const FSection& Section = Meshes.FindChecked(Pair.Value.Mesh).Sections[Slot.Section];
				for (int32 t = 0; t < Section.Triangles; t += ChunkTriangles)
				{
					Chunks.Add(FIntVector4(Section.FirstIndex + t * 3, FMath::Min(ChunkTriangles, Section.Triangles - t), 0, Slot.Slot));
				}
			}
		}
	}
	ENQUEUE_RENDER_COMMAND(FumenScene)(
		[Target = Data, NewMeshes = MoveTemp(NewMeshes), NewInstances = Instances, Chunks = MoveTemp(Chunks), bChunks = bStructureChanged,
		bVoxels = bStructureChanged || bVoxelsChanged](FRHICommandListImmediate& RHICmdList) mutable
	{
		for (const TRefCountPtr<const FStaticMeshLODResources>& LOD : NewMeshes)
		{
			Target->AppendMesh(RHICmdList, *LOD);
		}
		Target->Instances = MoveTemp(NewInstances);
		Target->bInstancesDirty = true;
		if (bChunks)
		{
			Target->Chunks = MoveTemp(Chunks);
			Target->bChunksDirty = true;
		}
		Target->Version += bVoxels ? 1 : 0;
	});
	NewMeshes.Reset();
	bStructureChanged = bInstancesChanged = bVoxelsChanged = false;
}
