using UnityEngine;
using UnityEngine.Rendering;
using UnityEngine.Rendering.Universal;

namespace Fumen
{
    /// <summary>Add to a URP Renderer asset to enable Fumen global illumination and reflections.</summary>
    public class FumenFeature : ScriptableRendererFeature
    {
        [System.Serializable]
        public class Settings
        {
            public RenderPassEvent injectionPoint = RenderPassEvent.BeforeRenderingTransparents;
            [Min(0)] public float intensity = 1f;
            [Tooltip("Darkens direct light near occluders. Traced bounce light is already occluded, so this is only a stylistic extra.")]
            [Range(0, 1)] public float aoStrength = 0f;
            [Range(1, 8)] public int raysPerPixel = 1;
            [Range(4, 64)] public int steps = 16;
            [Tooltip("World-space length of the screen-space part of a ray.")]
            [Min(0.01f)] public float maxDistance = 3f;
            [Tooltip("World-space depth a ray may pass behind a surface and still count as a hit.")]
            [Min(0.001f)] public float thickness = 0.3f;
            public bool halfResolution = true;
            [Tooltip("Weight of the new frame. Lower = smoother, slower to react.")]
            [Range(0.01f, 1)] public float temporalBlend = 0.1f;
            [Tooltip("Denoise radius of the first pass in trace pixels; each further pass doubles it. 0 disables.")]
            [Range(0, 4)] public float denoiseRadius = 1.5f;
            [Range(1, 4)] public int denoisePasses = 3;

            [Header("Surface cache")]
            [Tooltip("Keeps lit voxels of the scene around the camera, so off-screen surfaces, lights and the sky contribute.")]
            public bool worldFallback = true;
            [Tooltip("Voxels per axis per cascade. There are three cascades, each 4x larger than the last.")]
            [Range(16, 128)] public int voxelResolution = 64;
            [Tooltip("Voxel size of the finest cascade.")]
            [Min(0.01f)] public float voxelSize = 0.125f;
            [Tooltip("Faces relit per cascade per frame. Fixes the relighting cost; lower values react more slowly.")]
            [Range(1024, 65536)] public int surfaceUpdates = 8192;
            [Range(1, 4)] public int bounceRays = 1;
            public LayerMask voxelizeLayers = ~0;
            [Range(1000, 4000000)] public int maxTriangles = 500000;
            [Tooltip("Objects checked for changes per frame. Objects that are already moving are checked every frame.")]
            [Range(16, 4096)] public int checksPerFrame = 256;
            [Tooltip("Replaces URP's ambient light with the same light occluded by the scene, so closed rooms get dark. " +
                     "Turn off if objects use lightmaps or light probes.")]
            public bool occludeAmbient = true;

            [Header("Reflections")]
            [Tooltip("Also set Lighting > Environment Reflections > Intensity to 0, or the sky reflects twice.")]
            public bool reflections = true;
            [Tooltip("Rougher surfaces reuse the bounce light, which costs nothing extra.")]
            [Range(0.1f, 1)] public float reflectionMaxRoughness = 0.4f;
        }

        /// <summary>Picks up spawned or removed objects this frame instead of within a second.</summary>
        public static void MarkGeometryDirty() => FumenSceneGeometry.MarkAllDirty();

        public Settings settings = new Settings();

        // Serialized so builds include the shaders once the feature has been viewed in the editor.
        [SerializeField] ComputeShader sceneShader;
        [SerializeField] ComputeShader viewShader;
        [SerializeField] Shader materialShader;

        FumenPass pass;

        public override void Create()
        {
            Release();
#if UNITY_EDITOR
            Load(ref sceneShader, "FumenScene.compute");
            Load(ref viewShader, "FumenView.compute");
            Load(ref materialShader, "FumenMaterial.shader");
#endif
            if (sceneShader == null || viewShader == null || materialShader == null)
            {
                Debug.LogWarning("Fumen: shaders missing. Select the renderer asset in the editor once so they are saved with it.");
                return;
            }
            if (!SystemInfo.supportsComputeShaders || !SystemInfo.usesReversedZBuffer)
            {
                Debug.LogWarning("Fumen: needs compute shaders and D3D, Vulkan, Metal or console graphics. Effect disabled.");
                return;
            }
            pass = new FumenPass(sceneShader, viewShader, materialShader, settings);
        }

#if UNITY_EDITOR
        void Load<T>(ref T asset, string file) where T : Object
        {
            if (asset != null) return;
            asset = UnityEditor.AssetDatabase.LoadAssetAtPath<T>("Packages/com.fumen.ssgi/Shaders/" + file);
            if (asset != null) UnityEditor.EditorUtility.SetDirty(this);
        }
#endif

        public override void AddRenderPasses(ScriptableRenderer renderer, ref RenderingData renderingData)
        {
            if (pass == null) return;
            pass.renderPassEvent = settings.injectionPoint;
            pass.ConfigureInput(ScriptableRenderPassInput.Depth | ScriptableRenderPassInput.Normal | ScriptableRenderPassInput.Motion);
            renderer.EnqueuePass(pass);
        }

        protected override void Dispose(bool disposing) => Release();

        void Release()
        {
            pass?.Dispose();
            pass = null;
        }
    }
}
