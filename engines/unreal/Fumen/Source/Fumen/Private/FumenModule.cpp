#include "Interfaces/IPluginManager.h"
#include "Misc/Paths.h"
#include "Modules/ModuleManager.h"
#include "ShaderCore.h"

class FFumenModule : public IModuleInterface
{
public:
	virtual void StartupModule() override
	{
		// Must run before global shaders compile, hence LoadingPhase PostConfigInit.
		const FString ShaderDir = FPaths::Combine(IPluginManager::Get().FindPlugin(TEXT("Fumen"))->GetBaseDir(), TEXT("Shaders"));
		AddShaderSourceDirectoryMapping(TEXT("/Plugin/Fumen"), ShaderDir);
	}
};

IMPLEMENT_MODULE(FFumenModule, Fumen)
