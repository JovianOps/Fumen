using NUnit.Framework;
using UnityEditor;
using UnityEditor.Rendering;
using UnityEngine;

public class FumenShaderTests
{
    const string Shaders = "Packages/com.fumen.ssgi/Shaders/";

    [TestCase("FumenScene.compute", "Clear", "Voxelize", "Distance", "List", "Light", "ConeBuild")]
    [TestCase("FumenView.compute", "Prepare", "Trace", "Reflect", "Temporal", "Denoise", "Composite")]
    public void ComputeShaderCompiles(string file, params string[] kernels)
    {
        var shader = AssetDatabase.LoadAssetAtPath<ComputeShader>(Shaders + file);
        Assert.IsNotNull(shader, file + " not found");
        foreach (var message in ShaderUtil.GetComputeShaderMessages(shader))
            Assert.AreNotEqual(ShaderCompilerMessageSeverity.Error, message.severity, message.message);
        foreach (var kernel in kernels)
        {
            Assert.IsTrue(shader.HasKernel(kernel), kernel);
            Assert.IsTrue(shader.IsSupported(shader.FindKernel(kernel)), kernel + " is not supported");
        }
    }

    [Test]
    public void MaterialShaderCompiles()
    {
        var shader = Shader.Find("Hidden/Fumen/Material");
        Assert.IsNotNull(shader);
        Assert.IsFalse(ShaderUtil.ShaderHasError(shader));
    }
}
