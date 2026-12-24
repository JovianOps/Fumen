#pragma once

#include "CoreMinimal.h"
#include "RenderGraphResources.h"
#include "UObject/ObjectKey.h"
#include "UObject/WeakObjectPtr.h"

class FRDGBuilder;
class FRHIGPUBufferReadback;
class UMaterialInterface;
class UStaticMesh;
class UStaticMeshComponent;
class UWorld;
struct FStaticMeshLODResources;

/** Render thread copy of one world's static meshes, shared by all its views. */
struct FFumenSceneData
{
	TArray<FVector3f> Vertices;
	TArray<uint32> Indices;
	TArray<FVector4f> Instances;
	TArray<FIntVector4> Chunks; // first index, triangles, 0, instance
	TRefCountPtr<FRDGPooledBuffer> VertexBuffer, IndexBuffer, InstanceBuffer, ChunkBuffer;
	TRefCountPtr<FRDGPooledBuffer> Materials, Seen; // measured on screen
	bool bMeshesDirty = false, bInstancesDirty = false, bChunksDirty = false;
	int32 Version = 0; // changes whenever voxels are out of date

	FFumenSceneData();
	~FFumenSceneData();

	void AppendMesh(FRHICommandListImmediate& RHICmdList, const FStaticMeshLODResources& LOD);
	void Upload(FRDGBuilder& GraphBuilder);
	/** Voxels treat lamps in their own way, so they are rebuilt once a material turns out to glow, or is switched. */
	void WatchLamps(FRDGBuilder& GraphBuilder);
	void Release();

private:
	TUniquePtr<FRHIGPUBufferReadback> LampReadback;
	TArray<float> LampBrightness; // when the voxels were last built
	bool bReadingLamps = false;
};

/**
 * Game thread side: finds static mesh components, including instanced ones, and tracks what changes.
 * A mesh uploads once, however often it is used. New and removed objects are found by a scan about once a second.
 * Landscapes, skeletal meshes and brushes are not covered; only screen rays see them.
 */
class FFumenGeometry
{
public:
	static constexpr int32 Stride = 4;             // FUMEN_INSTANCE
	static constexpr int32 MaxMaterials = 4096;    // FUMEN_MATERIALS
	static constexpr int32 MaxInstances = 32766;   // FUMEN_MAX_INSTANCES
	static constexpr int32 ChunkTriangles = 64;    // one voxelize group

	FFumenGeometry() : Data(MakeShared<FFumenSceneData, ESPMode::ThreadSafe>()) {}
	void Update(UWorld* World, int32 MaxTriangles);

	/** Read and write on the render thread only. */
	const TSharedRef<FFumenSceneData, ESPMode::ThreadSafe> Data;

private:
	struct FSection { int32 FirstIndex, Triangles, Material; };
	struct FMesh { TArray<FSection> Sections; };
	struct FSlot { int32 Slot, Section, Instance; };
	struct FEntry
	{
		TWeakObjectPtr<UStaticMeshComponent> Component;
		TObjectKey<UStaticMesh> Mesh;
		FTransform Transform;
		TArray<FSlot> Slots;
		int32 Instances = 0;
		int32 Scan = 0;
		bool bMovable = false;
	};

	void Scan(UWorld* World, int32 MaxTriangles);
	void Register(FEntry& Entry, UStaticMeshComponent& Component, int32 MaxTriangles);
	void Unregister(FEntry& Entry);
	void Write(FEntry& Entry, UStaticMeshComponent& Component);
	const FMesh* FindOrAddMesh(UStaticMesh& Mesh);
	FVector4f MaterialData(const UMaterialInterface* Material);
	void Send();

	TMap<TObjectKey<UStaticMeshComponent>, FEntry> Entries;
	TMap<TObjectKey<UStaticMesh>, FMesh> Meshes;
	TMap<TPair<TObjectKey<UMaterialInterface>, FColor>, int32> Materials;
	TArray<TRefCountPtr<const FStaticMeshLODResources>> NewMeshes;
	TArray<FVector4f> Instances;
	TArray<int32> FreeSlots;
	int32 VertexCount = 0, IndexCount = 0, Triangles = 0;
	int32 ScanId = 0;
	uint64 LastFrame = MAX_uint64, NextScan = 0;
	bool bStructureChanged = false, bInstancesChanged = false, bVoxelsChanged = false, bWarned = false;
};
