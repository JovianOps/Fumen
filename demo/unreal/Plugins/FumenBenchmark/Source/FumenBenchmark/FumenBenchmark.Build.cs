using UnrealBuildTool;

public class FumenBenchmark : ModuleRules
{
	public FumenBenchmark(ReadOnlyTargetRules Target) : base(Target)
	{
		PCHUsage = PCHUsageMode.UseExplicitOrSharedPCHs;
		PrivateDependencyModuleNames.AddRange(new[] { "Core", "CoreUObject", "Engine", "ImageCore", "InputCore", "Json", "RenderCore", "RHI", "Slate", "SlateCore" });
	}
}
