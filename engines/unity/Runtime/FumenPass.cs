using System.Collections.Generic;
using UnityEngine;
using UnityEngine.Experimental.Rendering;
using UnityEngine.Rendering;
using UnityEngine.Rendering.RenderGraphModule;
using UnityEngine.Rendering.Universal;

namespace Fumen
{
    /// <summary>
    /// Surface cache (voxelize what changed, relight a fixed budget) -> material pass -> trace bounce light and
    /// reflections -> temporal -> denoise -> composite (becomes camera color).
    /// RenderGraph only (Unity 6+). Compatibility mode is not supported.
    /// </summary>
    class FumenPass : ScriptableRenderPass, System.IDisposable
    {
        const int Cascades = 3; // FUMEN_CASCADES in FumenUnity.hlsl
        const float CascadeScale = 4;
        const int Faces = 6;
        const int OriginSnap = 4; // windows move in steps, so walking does not re-voxelize every frame

        // Everything one camera remembers between frames.
        const float SettledFrames = 128; // averaged once nothing in the scene changes

        class View
        {
            public RTHandle faces, radiance, indirect, coverage, distance, geometry, trace, filterA, filterB, lit;
            public RTHandle reflect, reflectFiltered, reflectOut;
            public readonly RTHandle[] scratch = new RTHandle[2], cone = new RTHandle[2], history = new RTHandle[2], reflectHistory = new RTHandle[2];
            public readonly RTHandle[] info = new RTHandle[2], reflectInfo = new RTHandle[2]; // view depth, frames averaged
            public GraphicsBuffer faceList, faceCount;
            public readonly Vector3Int[] origin = new Vector3Int[Cascades];
            public readonly float[] size = new float[Cascades];
            public readonly int[] version = new int[Cascades];
            public int resolution, nextCascade, ping;
            public bool historyValid;
            public Vector2Int traceSize;
            public Matrix4x4 prevVP;
            // Frames since something changed. The longer nothing does, the more frames are averaged.
            public int stillLight, stillScene, stillView, seenLight = -1, seenScene = -1;

            // 0 while light is changing, 1 once nothing has changed for a while. A moving object only changes the
            // light near it, so it holds the average low instead of making the whole picture flicker.
            public float Settled => Mathf.Min(Mathf.Clamp01((stillLight - 90) / 120f), Mathf.Clamp(0.2f + (stillScene - 180) / 120f, 0.2f, 1));

            public void ReleaseScene()
            {
                foreach (var t in new[] { faces, radiance, indirect, coverage, distance, scratch[0], scratch[1], cone[0], cone[1] }) t?.Release();
                faceList?.Release();
                faceCount?.Release();
            }

            public void ReleaseScreen()
            {
                foreach (var t in new[] { geometry, trace, filterA, filterB, lit, reflect, reflectFiltered, reflectOut,
                             history[0], history[1], reflectHistory[0], reflectHistory[1], info[0], info[1], reflectInfo[0], reflectInfo[1] }) t?.Release();
            }
        }

        class Data
        {
            public FumenPass pass;
            public View view;
            public Settings s;
            public TextureHandle color, depth, normals, motion, albedo, material, output;
            public Matrix4x4 vp, invVP, viewMatrix, prevVP;
            public float settled, settledView;
            public Vector4 camera, screen, texel, misc, scene, ambient, depthScale;
            public readonly Vector4[] cascade = new Vector4[Cascades];
            public bool world, historyValid, replaceAmbient, reset;
            public int rebuild;
            public Vector3Int prevOrigin;
        }

        // Copy of the values the render function needs, so changing a setting mid-frame cannot tear it.
        struct Settings
        {
            public Vector4 parameters, parameters2;
            public float denoiseRadius;
            public int denoisePasses, updates;
            public bool reflections;
        }

        class MaterialData { public RendererListHandle list; }

        readonly ComputeShader scene, viewCS;
        readonly Shader materialShader;
        readonly FumenFeature.Settings s;
        readonly FumenSceneGeometry geometry = new();
        readonly Dictionary<Camera, View> views = new();
        readonly List<ShaderTagId> materialTags = new() { new ShaderTagId("UniversalForward"), new ShaderTagId("UniversalForwardOnly"), new ShaderTagId("UniversalGBuffer") };
        readonly Vector4[] sky = new Vector4[6], sh = new Vector4[7];
        readonly int clear, voxelize, distance, list, light, coneBuild, prepare, trace, reflect, temporal, denoise, composite;
        static readonly Vector3[] SkyDirections = { Vector3.right, Vector3.left, Vector3.up, Vector3.down, Vector3.forward, Vector3.back };
        readonly Color[] skyColors = new Color[6];

        public FumenPass(ComputeShader scene, ComputeShader view, Shader materialShader, FumenFeature.Settings settings)
        {
            this.scene = scene;
            viewCS = view;
            this.materialShader = materialShader;
            s = settings;
            clear = scene.FindKernel("Clear");
            voxelize = scene.FindKernel("Voxelize");
            distance = scene.FindKernel("Distance");
            list = scene.FindKernel("List");
            light = scene.FindKernel("Light");
            coneBuild = scene.FindKernel("ConeBuild");
            prepare = view.FindKernel("Prepare");
            trace = view.FindKernel("Trace");
            reflect = view.FindKernel("Reflect");
            temporal = view.FindKernel("Temporal");
            denoise = view.FindKernel("Denoise");
            composite = view.FindKernel("Composite");
            requiresIntermediateTexture = true;
        }

        public override void RecordRenderGraph(RenderGraph rg, ContextContainer frameData)
        {
            var res = frameData.Get<UniversalResourceData>();
            var cam = frameData.Get<UniversalCameraData>();
            if (res.isActiveTargetBackBuffer) return;
            if (cam.cameraType == CameraType.Preview || cam.cameraType == CameraType.Reflection) return;
            if (cam.cameraTargetDescriptor.msaaSamples > 1) return; // MSAA color cannot be sampled as Texture2D.
            if (cam.cameraTargetDescriptor.volumeDepth > 1) return; // single-pass stereo is not supported
            if (!res.cameraDepthTexture.IsValid() || !res.cameraNormalsTexture.IsValid() || !res.motionVectorColor.IsValid()) return;

            var size = new Vector2Int(cam.cameraTargetDescriptor.width, cam.cameraTargetDescriptor.height);
            int div = s.halfResolution ? 2 : 1;
            var traceSize = new Vector2Int(Mathf.Max(1, size.x / div), Mathf.Max(1, size.y / div));
            if (!views.TryGetValue(cam.camera, out var view))
            {
                PruneDestroyedCameras();
                views.Add(cam.camera, view = new View());
            }
            if (view.traceSize != traceSize) CreateScreen(view, traceSize);
            if (view.resolution != s.voxelResolution) CreateScene(view, s.voxelResolution);
            view.ping ^= 1;

            DrawMaterials(rg, frameData, size, out var albedo, out var material);
            using var builder = rg.AddUnsafePass<Data>("Fumen", out var d);
            d.pass = this;
            d.view = view;
            Vector3 eye = cam.worldSpaceCameraPos;
            bool ready = geometry.Update(s.voxelizeLayers, s.maxTriangles, s.checksPerFrame, eye);
            d.world = s.worldFallback && ready;
            PlanCascades(d, view, eye);

            // This projection matches render texture memory; negating y where textures start at the top turns it
            // into one that maps texture uv * 2 - 1.
            Matrix4x4 projection = GL.GetGPUProjectionMatrix(cam.GetProjectionMatrix(), true);
            if (SystemInfo.graphicsUVStartsAtTop) projection.SetRow(1, -projection.GetRow(1));
            var inverse = projection.inverse;
            d.viewMatrix = cam.GetViewMatrix();
            d.vp = projection * d.viewMatrix;
            d.invVP = d.vp.inverse;
            d.depthScale = new Vector4(-inverse.m22, -inverse.m23, inverse.m32, inverse.m33);
            d.camera = eye;
            d.screen = new Vector4(1f / size.x, 1f / size.y, size.x, size.y);
            d.texel = new Vector4(1f / traceSize.x, 1f / traceSize.y, traceSize.x, traceSize.y);
            d.historyValid = view.historyValid;
            view.historyValid = true;
            d.misc = new Vector4(Time.renderedFrameCount % 1024, d.historyValid ? 1 : 0, d.world ? 1 : 0, 1);
            d.scene = new Vector4(view.resolution, s.surfaceUpdates, s.bounceRays, geometry.LightCount);
            d.s = new Settings
            {
                parameters = new Vector4(s.intensity, s.aoStrength, s.maxDistance, s.thickness),
                parameters2 = new Vector4(s.raysPerPixel, s.steps, s.temporalBlend, s.reflections ? s.reflectionMaxRoughness : 0),
                denoiseRadius = s.denoiseRadius,
                denoisePasses = s.denoisePasses,
                updates = s.surfaceUpdates,
                reflections = s.reflections,
            };
            view.stillLight = view.seenLight == geometry.LightVersion && !(d.rebuild >= 0 && d.reset) ? view.stillLight + 1 : 0;
            view.stillScene = view.seenScene == geometry.Version ? view.stillScene + 1 : 0;
            view.stillView = view.prevVP == d.vp ? view.stillView + 1 : 0;
            view.seenLight = geometry.LightVersion;
            view.seenScene = geometry.Version;
            d.prevVP = d.historyValid ? view.prevVP : d.vp;
            view.prevVP = d.vp;
            d.settled = view.Settled;
            d.settledView = Mathf.Min(d.settled, Mathf.Max(0.15f, view.stillView / 120f));
            d.replaceAmbient = s.occludeAmbient && d.world;
            SetAmbient(d);

            d.color = res.activeColorTexture;
            d.depth = res.cameraDepthTexture;
            d.normals = res.cameraNormalsTexture;
            d.motion = res.motionVectorColor;
            d.albedo = albedo;
            d.material = material;
            var outDesc = rg.GetTextureDesc(d.color);
            outDesc.name = "Fumen_Output";
            outDesc.clearBuffer = false;
            outDesc.enableRandomWrite = true;
            if (!SystemInfo.IsFormatSupported(outDesc.colorFormat, GraphicsFormatUsage.LoadStore)) outDesc.colorFormat = GraphicsFormat.R16G16B16A16_SFloat;
            d.output = rg.CreateTexture(outDesc);

            builder.UseTexture(d.color);
            builder.UseTexture(d.depth);
            builder.UseTexture(d.normals);
            builder.UseTexture(d.motion);
            builder.UseTexture(d.albedo);
            builder.UseTexture(d.material);
            builder.UseTexture(d.output, AccessFlags.Write);
            builder.AllowPassCulling(false);
            builder.SetRenderFunc(static (Data data, UnsafeGraphContext ctx) =>
                data.pass.Execute(CommandBufferHelpers.GetNativeCommandBuffer(ctx.cmd), data));
            res.cameraColor = d.output;
        }

        // At most one cascade is voxelized per frame. The others keep their previous window, which stays valid.
        void PlanCascades(Data d, View view, Vector3 eye)
        {
            d.rebuild = -1;
            if (d.world)
            {
                for (int k = 0; k < Cascades; k++)
                {
                    int c = (view.nextCascade + k) % Cascades;
                    float cell = s.voxelSize * Mathf.Pow(CascadeScale, c);
                    var origin = Vector3Int.RoundToInt(eye / (cell * OriginSnap)) * OriginSnap - Vector3Int.one * (view.resolution / 2);
                    bool resized = view.size[c] != cell;
                    if (view.version[c] == geometry.Version && view.origin[c] == origin && !resized) continue;
                    d.rebuild = c;
                    d.reset = resized || view.version[c] < 0;
                    d.prevOrigin = view.origin[c];
                    view.size[c] = cell;
                    view.origin[c] = origin;
                    view.version[c] = geometry.Version;
                    view.nextCascade = (c + 1) % Cascades;
                    break;
                }
                for (int c = 0; c < Cascades; c++) d.world &= view.version[c] >= 0; // needs every cascade once
            }
            for (int c = 0; c < Cascades; c++)
                d.cascade[c] = new Vector4(view.origin[c].x, view.origin[c].y, view.origin[c].z, view.size[c]);
        }

        // Exact base color, metallic and roughness, which forward rendering does not keep.
        void DrawMaterials(RenderGraph rg, ContextContainer frameData, Vector2Int size, out TextureHandle albedo, out TextureHandle material)
        {
            var rendering = frameData.Get<UniversalRenderingData>();
            var cam = frameData.Get<UniversalCameraData>();
            var drawing = RenderingUtils.CreateDrawingSettings(materialTags, rendering, cam, frameData.Get<UniversalLightData>(), SortingCriteria.CommonOpaque);
            drawing.overrideShader = materialShader;
            drawing.overrideShaderPassIndex = 0;
            drawing.perObjectData = PerObjectData.None;
            var filtering = new FilteringSettings(RenderQueueRange.opaque);

            var desc = new TextureDesc(size.x, size.y) { clearBuffer = true, clearColor = Color.clear, filterMode = FilterMode.Point };
            desc.name = "Fumen_Albedo";
            desc.colorFormat = GraphicsFormat.R8G8B8A8_SRGB;
            albedo = rg.CreateTexture(desc);
            desc.name = "Fumen_Material";
            desc.colorFormat = GraphicsFormat.R8G8_UNorm;
            material = rg.CreateTexture(desc);
            desc.name = "Fumen_MaterialDepth";
            desc.colorFormat = GraphicsFormat.None;
            desc.depthBufferBits = DepthBits.Depth32;
            var depth = rg.CreateTexture(desc);

            using var builder = rg.AddRasterRenderPass<MaterialData>("Fumen Materials", out var d);
            d.list = rg.CreateRendererList(new RendererListParams(rendering.cullResults, drawing, filtering));
            builder.UseRendererList(d.list);
            builder.SetRenderAttachment(albedo, 0);
            builder.SetRenderAttachment(material, 1);
            builder.SetRenderAttachmentDepth(depth);
            builder.SetRenderFunc(static (MaterialData data, RasterGraphContext ctx) => ctx.cmd.DrawRendererList(data.list));
        }

        // URP adds the ambient probe without occlusion. With occludeAmbient the same probe lights escaping rays
        // instead, and composite removes URP's version. Otherwise cached surfaces just receive it flat.
        void SetAmbient(Data d)
        {
            var probe = RenderSettings.ambientProbe;
            probe.Evaluate(SkyDirections, skyColors);
            for (int i = 0; i < 6; i++) sky[i] = d.replaceAmbient ? Vector4.Max(skyColors[i], Vector4.zero) : Vector4.zero;
            Vector4 average = Vector4.zero;
            foreach (var c in skyColors) average += Vector4.Max(c, Vector4.zero) / 6;
            d.ambient = d.replaceAmbient ? Vector4.zero : average;
            for (int c = 0; c < 3; c++)
            {
                sh[c] = new Vector4(probe[c, 3], probe[c, 1], probe[c, 2], probe[c, 0] - probe[c, 6]);
                sh[c + 3] = new Vector4(probe[c, 4], probe[c, 5], probe[c, 6] * 3, probe[c, 7]);
            }
            sh[6] = new Vector4(probe[0, 8], probe[1, 8], probe[2, 8], 1);
        }

        void Execute(CommandBuffer cmd, Data d)
        {
            var v = d.view;
            foreach (var cs in new[] { scene, viewCS })
            {
                cmd.SetComputeMatrixParam(cs, "_FumenVP", d.vp);
                cmd.SetComputeMatrixParam(cs, "_FumenInvVP", d.invVP);
                cmd.SetComputeMatrixParam(cs, "_FumenView", d.viewMatrix);
                cmd.SetComputeVectorParam(cs, "_FumenCamera", d.camera);
                cmd.SetComputeVectorParam(cs, "_FumenParams", d.s.parameters);
                cmd.SetComputeVectorParam(cs, "_FumenParams2", d.s.parameters2);
                cmd.SetComputeVectorParam(cs, "_FumenTexel", d.texel);
                cmd.SetComputeVectorParam(cs, "_FumenScreen", d.screen);
                cmd.SetComputeVectorParam(cs, "_FumenMisc", d.misc);
                cmd.SetComputeVectorParam(cs, "_FumenScene", d.scene);
                cmd.SetComputeVectorParam(cs, "_FumenSunDir", geometry.SunDirection);
                cmd.SetComputeVectorParam(cs, "_FumenSunColor", geometry.SunColor);
                cmd.SetComputeVectorParam(cs, "_FumenAmbient", d.ambient);
                cmd.SetComputeVectorArrayParam(cs, "_FumenSky", sky);
                cmd.SetComputeVectorArrayParam(cs, "_FumenCascade", d.cascade);
                cmd.SetComputeVectorParam(cs, "_FumenDepthScale", d.depthScale);
            }
            cmd.SetComputeVectorArrayParam(viewCS, "_FumenSH", sh);
            cmd.SetComputeFloatParam(viewCS, "_FumenReplaceAmbient", d.replaceAmbient ? 1 : 0);

            if (d.rebuild >= 0) Voxelize(cmd, d);
            if (d.world) Relight(cmd, d);
            TraceView(cmd, d);
        }

        void SetOrigin(CommandBuffer cmd, Vector3Int origin, int cascade, Vector3Int previous, int value)
        {
            cmd.SetComputeIntParams(scene, "_FumenOrigin", origin.x, origin.y, origin.z, cascade);
            cmd.SetComputeIntParams(scene, "_FumenPrevOrigin", previous.x, previous.y, previous.z, value);
        }

        void Voxelize(CommandBuffer cmd, Data d)
        {
            var v = d.view;
            int c = d.rebuild, groups = (v.resolution + 3) / 4;
            var origin = v.origin[c];
            cmd.BeginSample("Fumen Voxelize");
            SetOrigin(cmd, origin, c, default, 0);
            foreach (int kernel in new[] { clear, voxelize, list }) cmd.SetComputeTextureParam(scene, kernel, "_FumenCoverageRW", v.coverage);
            cmd.SetComputeTextureParam(scene, clear, "_FumenFacesRW", v.faces);
            cmd.SetComputeTextureParam(scene, clear, "_FumenDistanceRW", v.scratch[0]);
            cmd.DispatchCompute(scene, clear, groups, groups, groups);

            cmd.SetComputeTextureParam(scene, voxelize, "_FumenFacesRW", v.faces);
            cmd.SetComputeTextureParam(scene, voxelize, "_FumenDistanceRW", v.scratch[0]);
            cmd.SetComputeBufferParam(scene, voxelize, "_FumenVertices", geometry.Vertices);
            cmd.SetComputeBufferParam(scene, voxelize, "_FumenIndices", geometry.Indices);
            cmd.SetComputeBufferParam(scene, voxelize, "_FumenChunks", geometry.Chunks);
            cmd.SetComputeBufferParam(scene, voxelize, "_FumenInstances", geometry.Instances);
            for (int first = 0; first < geometry.ChunkCount; first += 65535) // dispatch size limit
            {
                cmd.SetComputeIntParam(scene, "_FumenGroupStart", first);
                cmd.DispatchCompute(scene, voxelize, Mathf.Min(65535, geometry.ChunkCount - first), 1, 1);
            }

            for (int axis = 0; axis < 3; axis++)
            {
                SetOrigin(cmd, origin, c, default, axis);
                cmd.SetComputeTextureParam(scene, distance, "_FumenDistanceSource", v.scratch[axis & 1]);
                cmd.SetComputeTextureParam(scene, distance, "_FumenDistanceRW", axis == 2 ? v.distance : v.scratch[1 - (axis & 1)]);
                cmd.DispatchCompute(scene, distance, groups, groups, groups);
            }

            cmd.SetBufferData(v.faceCount, new[] { 0 }, 0, c, 1);
            SetOrigin(cmd, origin, c, d.prevOrigin, d.reset ? 1 : 0);
            cmd.SetComputeTextureParam(scene, list, "_FumenFacesRW", v.faces);
            cmd.SetComputeBufferParam(scene, list, "_FumenInstances", geometry.Instances);
            cmd.SetComputeTextureParam(scene, list, "_FumenRadianceOut", v.radiance);
            cmd.SetComputeTextureParam(scene, list, "_FumenIndirectRW", v.indirect);
            cmd.SetComputeTextureParam(scene, list, "_FumenDistanceRW", v.distance);
            cmd.SetComputeBufferParam(scene, list, "_FumenFaceCount", v.faceCount);
            cmd.SetComputeBufferParam(scene, list, "_FumenFaceListRW", v.faceList);
            cmd.DispatchCompute(scene, list, groups, groups, groups);
            cmd.EndSample("Fumen Voxelize");
        }

        void Relight(CommandBuffer cmd, Data d)
        {
            var v = d.view;
            cmd.BeginSample("Fumen Relight");
            cmd.SetComputeTextureParam(scene, light, "_FumenFaces", v.faces);
            cmd.SetComputeTextureParam(scene, light, "_FumenRadianceRW", v.radiance);
            cmd.SetComputeTextureParam(scene, light, "_FumenIndirectRW", v.indirect);
            cmd.SetComputeTextureParam(scene, light, "_FumenDistance", v.distance);
            cmd.SetComputeBufferParam(scene, light, "_FumenInstances", geometry.Instances);
            cmd.SetComputeBufferParam(scene, light, "_FumenLights", geometry.Lights);
            cmd.SetComputeBufferParam(scene, light, "_FumenFaceList", v.faceList);
            cmd.SetComputeBufferParam(scene, light, "_FumenFaceCountRO", v.faceCount);
            for (int c = 0; c < Cascades; c++)
            {
                SetOrigin(cmd, v.origin[c], c, default, (int)(255 * d.settled));
                cmd.DispatchCompute(scene, light, (d.s.updates + 63) / 64, 1, 1);
            }

            int turn = (int)d.misc.x % Cascades;
            for (int mip = 0; mip < 2; mip++)
            {
                SetOrigin(cmd, v.origin[turn], turn, default, mip);
                cmd.SetComputeTextureParam(scene, coneBuild, "_FumenFaces", v.faces);
                cmd.SetComputeTextureParam(scene, coneBuild, "_FumenRadiance", v.radiance);
                cmd.SetComputeTextureParam(scene, coneBuild, "_FumenDistance", v.distance);
                cmd.SetComputeTextureParam(scene, coneBuild, "_FumenConeFine", v.cone[1 - mip]);
                cmd.SetComputeTextureParam(scene, coneBuild, "_FumenConeRW", v.cone[mip]);
                int groups = ((v.resolution >> mip) + 5) / 4;
                cmd.DispatchCompute(scene, coneBuild, groups, groups, groups);
            }
            cmd.EndSample("Fumen Relight");
        }

        void TraceView(CommandBuffer cmd, Data d)
        {
            var v = d.view;
            int read = v.ping, write = 1 - v.ping;
            cmd.BeginSample("Fumen Trace");
            Bind(cmd, prepare, d);
            Dispatch(cmd, prepare, d, v.geometry);
            Bind(cmd, trace, d);
            cmd.SetComputeTextureParam(viewCS, trace, "_FumenColor", d.historyValid ? v.lit : d.color);
            Dispatch(cmd, trace, d, v.trace);
            Accumulate(cmd, d, v.trace, v.history, v.info, d.settled);
            var gi = v.history[write];
            if (d.s.denoiseRadius > 0)
                for (int i = 0; i < d.s.denoisePasses; i++)
                {
                    var target = (i & 1) == 0 ? v.filterA : v.filterB;
                    Blur(cmd, d, gi, target, d.s.denoiseRadius * (1 << i), false);
                    gi = target;
                }
            cmd.EndSample("Fumen Trace");

            if (d.s.reflections)
            {
                cmd.BeginSample("Fumen Reflect");
                Bind(cmd, reflect, d);
                cmd.SetComputeTextureParam(viewCS, reflect, "_FumenColor", d.historyValid ? v.lit : d.color);
                Dispatch(cmd, reflect, d, v.reflect);
                Accumulate(cmd, d, v.reflect, v.reflectHistory, v.reflectInfo, d.settledView);
                Blur(cmd, d, v.reflectHistory[write], v.reflectFiltered, 1.5f, true);
                Blur(cmd, d, v.reflectFiltered, v.reflectOut, 3f, true);
                cmd.EndSample("Fumen Reflect");
            }

            cmd.BeginSample("Fumen Composite");
            Bind(cmd, composite, d);
            cmd.SetComputeTextureParam(viewCS, composite, "_FumenColor", d.color);
            cmd.SetComputeTextureParam(viewCS, composite, "_FumenInput", gi);
            cmd.SetComputeTextureParam(viewCS, composite, "_FumenReflection", v.reflectOut);
            cmd.SetComputeTextureParam(viewCS, composite, "_FumenLit", v.lit);
            cmd.SetComputeTextureParam(viewCS, composite, "_FumenOutput", d.output);
            cmd.DispatchCompute(viewCS, composite, ((int)d.screen.z + 7) / 8, ((int)d.screen.w + 7) / 8, 1);
            cmd.EndSample("Fumen Composite");
        }

        void Accumulate(CommandBuffer cmd, Data d, RTHandle samples, RTHandle[] history, RTHandle[] info, float settled)
        {
            int read = d.view.ping, write = 1 - d.view.ping;
            float least = 1 / Mathf.Max(d.s.parameters2.z, 0.001f);
            Bind(cmd, temporal, d);
            cmd.SetComputeTextureParam(viewCS, temporal, "_FumenInput", samples);
            cmd.SetComputeTextureParam(viewCS, temporal, "_FumenHistory", history[read]);
            cmd.SetComputeTextureParam(viewCS, temporal, "_FumenInfo", info[read]);
            cmd.SetComputeTextureParam(viewCS, temporal, "_FumenInfoOut", info[write]);
            cmd.SetComputeMatrixParam(viewCS, "_FumenPrevVP", d.prevVP);
            cmd.SetComputeVectorParam(viewCS, "_FumenSettle", new Vector4(Mathf.Lerp(least, Mathf.Max(least, SettledFrames), settled), 2 + 6 * settled));
            Dispatch(cmd, temporal, d, history[write]);
        }

        void Blur(CommandBuffer cmd, Data d, RTHandle source, RTHandle target, float radius, bool byRoughness)
        {
            Bind(cmd, denoise, d);
            cmd.SetComputeVectorParam(viewCS, "_FumenBlur", new Vector4(radius, byRoughness ? 1 : 0));
            cmd.SetComputeTextureParam(viewCS, denoise, "_FumenInput", source);
            Dispatch(cmd, denoise, d, target);
        }

        // Inputs that never change within a frame. Unity ignores the ones a kernel does not declare.
        void Bind(CommandBuffer cmd, int kernel, Data d)
        {
            var v = d.view;
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenDepth", d.depth);
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenNormals", d.normals);
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenMotion", d.motion);
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenAlbedo", d.albedo);
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenMaterial", d.material);
            if (kernel != prepare) cmd.SetComputeTextureParam(viewCS, kernel, "_FumenGeometry", v.geometry);
            if (kernel != trace && kernel != reflect && kernel != composite) return;
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenFaces", v.faces);
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenRadiance", v.radiance);
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenDistance", v.distance);
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenCone0", v.cone[0]);
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenCone1", v.cone[1]);
            if (kernel == composite) cmd.SetComputeBufferParam(viewCS, kernel, "_FumenInstances", geometry.Instances ?? v.faceList);
        }

        void Dispatch(CommandBuffer cmd, int kernel, Data d, RTHandle target)
        {
            cmd.SetComputeTextureParam(viewCS, kernel, "_FumenOutput", target);
            cmd.DispatchCompute(viewCS, kernel, ((int)d.texel.z + 7) / 8, ((int)d.texel.w + 7) / 8, 1);
        }

        static void CreateScreen(View v, Vector2Int size)
        {
            v.ReleaseScreen();
            v.traceSize = size;
            v.historyValid = false;
            RTHandle New(string name, GraphicsFormat format = GraphicsFormat.R16G16B16A16_SFloat) => RTHandles.Alloc(size.x, size.y, colorFormat: format, filterMode: FilterMode.Bilinear,
                wrapMode: TextureWrapMode.Clamp, enableRandomWrite: true, name: "Fumen_" + name);
            v.geometry = New("Geometry");
            v.trace = New("Trace");
            v.filterA = New("FilterA");
            v.filterB = New("FilterB");
            v.lit = New("Lit");
            v.reflect = New("Reflect");
            v.reflectFiltered = New("ReflectFiltered");
            v.reflectOut = New("ReflectOut");
            for (int i = 0; i < 2; i++)
            {
                v.history[i] = New("History");
                v.reflectHistory[i] = New("ReflectHistory");
                v.info[i] = New("Info", GraphicsFormat.R16G16_SFloat);
                v.reflectInfo[i] = New("ReflectInfo", GraphicsFormat.R16G16_SFloat);
            }
        }

        static void CreateScene(View v, int n)
        {
            v.ReleaseScene();
            v.resolution = n;
            RTHandle New(string name, int x, int y, int z, GraphicsFormat format) => RTHandles.Alloc(x, y, slices: z, dimension: TextureDimension.Tex3D,
                colorFormat: format, filterMode: FilterMode.Bilinear, wrapMode: TextureWrapMode.Clamp, enableRandomWrite: true, name: "Fumen_" + name);
            v.faces = New("Faces", n * Cascades, n, n * Faces, GraphicsFormat.R32_SInt);
            v.coverage = New("Coverage", n * 5, n, n * Faces, GraphicsFormat.R32_SInt);
            v.radiance = New("Radiance", n * Cascades, n, n * Faces, GraphicsFormat.R32_SInt);
            v.indirect = New("Indirect", n * Cascades, n, n * Faces * 2, GraphicsFormat.R32_SInt);
            v.distance = New("Distance", n * Cascades, n, n, GraphicsFormat.R8_UInt);
            for (int i = 0; i < 2; i++)
            {
                v.scratch[i] = New("Scratch", n, n, n, GraphicsFormat.R8_UInt);
                int m = (n >> i) + 2;
                v.cone[i] = New("Cone", m * Cascades, m, m * Faces, GraphicsFormat.R16G16B16A16_SFloat);
            }
            v.faceList = new GraphicsBuffer(GraphicsBuffer.Target.Structured, Cascades * n * n * n, 4);
            v.faceCount = new GraphicsBuffer(GraphicsBuffer.Target.Structured, Cascades, 4);
            v.faceCount.SetData(new int[Cascades]);
            for (int c = 0; c < Cascades; c++) v.version[c] = -1;
        }

        void PruneDestroyedCameras()
        {
            foreach (var cam in new List<Camera>(views.Keys))
            {
                if (cam != null) continue; // Unity null check: true for destroyed cameras.
                views[cam].ReleaseScene();
                views[cam].ReleaseScreen();
                views.Remove(cam);
            }
        }

        public void Dispose()
        {
            foreach (var v in views.Values)
            {
                v.ReleaseScene();
                v.ReleaseScreen();
            }
            views.Clear();
            geometry.Dispose();
        }
    }
}
