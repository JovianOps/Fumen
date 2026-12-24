#include "FumenSubsystem.h"
#include "FumenViewExtension.h"
#include "SceneViewExtension.h"

void UFumenSubsystem::Initialize(FSubsystemCollectionBase& Collection)
{
	Super::Initialize(Collection);
	Extension = FSceneViewExtensions::NewExtension<FFumenViewExtension>();
}

void UFumenSubsystem::Deinitialize()
{
	if (Extension)
	{
		Extension->ReleaseHistories();
	}
	Extension.Reset();
	Super::Deinitialize();
}
