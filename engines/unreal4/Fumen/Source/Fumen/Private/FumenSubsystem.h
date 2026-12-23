#pragma once

#include "Subsystems/EngineSubsystem.h"
#include "FumenSubsystem.generated.h"

class FFumenViewExtension;

/** Owns the Fumen scene view extension for the engine's lifetime. */
UCLASS()
class UFumenSubsystem : public UEngineSubsystem
{
	GENERATED_BODY()

public:
	virtual void Initialize(FSubsystemCollectionBase& Collection) override;
	virtual void Deinitialize() override;

private:
	TSharedPtr<FFumenViewExtension, ESPMode::ThreadSafe> Extension;
};
