using System.Collections.Generic;
using UnityEngine;
using UnityEngine.Rendering;
using UnityEngine.SceneManagement;

namespace Fumen
{
    /// <summary>
    /// Scene meshes, materials and lights for the surface cache, shared by all cameras of one renderer feature.
    /// Mesh data uploads once per mesh. Adding, removing or moving an object only touches that object.
    /// New and destroyed objects are found by a scan every second, on scene loads and after MarkAllDirty().
    /// </summary>
    class FumenSceneGeometry : System.IDisposable
    {
        const int Stride = 5;            // float4 per instance: world rows 0-2; albedo, (1 + roughness) * winding sign; emission, metallic (+2 = two-sided)
        const int ChunkTriangles = 64;   // one voxelize group
        const int MaxInstances = 32766;  // FUMEN_MAX_INSTANCES
        const int MaxLights = 32;
        const int ScanInterval = 60;

        static int dirtyVersion;
        public static void MarkAllDirty() => dirtyVersion++;

        static FumenSceneGeometry()
        {
            SceneManager.sceneLoaded += (_, _) => dirtyVersion++;
            SceneManager.sceneUnloaded += _ => dirtyVersion++;
#if UNITY_EDITOR
            UnityEditor.EditorApplication.hierarchyChanged += () => dirtyVersion++;
#endif
        }

        class Entry
        {
            public MeshRenderer renderer;
            public MeshFilter filter;
            public Mesh mesh; // null = nothing registered
            public Matrix4x4 matrix;
            public int watch; // frames left to check every frame
            public int scan;
            public readonly List<(int slot, int sub)> slots = new();
        }

        struct SubRange { public int first, triangles; }

        readonly Dictionary<MeshRenderer, Entry> byRenderer = new();
        readonly List<Entry> entries = new();
        readonly List<Entry> watched = new();
        readonly Dictionary<Mesh, SubRange[]> meshes = new();
        readonly Dictionary<(Mesh, int), Stack<int>> free = new(); // slots whose chunks can be reused
        readonly List<Vector3> vertices = new();
        readonly List<int> indices = new();
        readonly List<Vector4Int> chunks = new();
        readonly List<Vector4> data = new();
        readonly List<Material> materials = new();
        readonly List<Vector3> meshVertices = new();
        readonly List<int> meshIndices = new();
        readonly List<Light> lights = new();
        readonly List<(float distance, Light light)> near = new();
        readonly Vector4[] lightData = new Vector4[MaxLights * 3];
        readonly Dictionary<Texture, Color> textureColors = new();
        readonly Queue<Texture> textureQueue = new();
        RenderTexture pixel;
        int triangles, idleTriangles, cursor, scan, lastFrame = -1, scannedVersion = -1, nextScan;
        int uploadedVertices, uploadedIndices, dirtyFrom = int.MaxValue, dirtyTo;
        bool structureChanged, voxelsChanged, warned;
        int builtLayers, builtMax;

        struct Vector4Int { public int x, y, z, w; }

        public GraphicsBuffer Vertices { get; private set; }
        public GraphicsBuffer Indices { get; private set; }
        public GraphicsBuffer Chunks { get; private set; }
        public GraphicsBuffer Instances { get; private set; }
        public GraphicsBuffer Lights { get; private set; }
        public int ChunkCount => chunks.Count;
        public int LightCount { get; private set; }
        public Vector4 SunDirection { get; private set; }
        public Vector4 SunColor { get; private set; }
        public int LightVersion { get; private set; } // changes with any light or the ambient probe
        Vector4 seenSunDirection, seenSunColor;
        UnityEngine.Rendering.SphericalHarmonicsL2 seenProbe;
        int seenLights;
        /// <summary>Changes whenever voxels are out of date.</summary>
        public int Version { get; private set; }

        /// <returns>False when there is nothing to voxelize.</returns>
        public bool Update(LayerMask layers, int maxTriangles, int checksPerFrame, Vector3 eye)
        {
            if (lastFrame != Time.renderedFrameCount)
            {
                lastFrame = Time.renderedFrameCount;
                if (builtLayers != layers.value || builtMax != maxTriangles)
                {
                    Clear();
                    builtLayers = layers.value;
                    builtMax = maxTriangles;
                }
                if (scannedVersion != dirtyVersion || --nextScan <= 0) Scan();
                AverageNextTexture();
                for (int i = watched.Count - 1; i >= 0; i--)
                {
                    var e = watched[i];
                    e.watch = Check(e) ? 30 : e.watch - 1;
                    if (e.watch <= 0) watched.RemoveAt(i);
                }
                for (int i = Mathf.Min(checksPerFrame, entries.Count); i > 0; i--)
                {
                    cursor = (cursor + 1) % entries.Count;
                    var e = entries[cursor];
                    if (e.watch <= 0 && Check(e)) Watch(e);
                }
                // Removed objects keep their slots for reuse. Start over once they outweigh what is left.
                if (idleTriangles > 20000 && idleTriangles * 2 > triangles)
                {
                    Clear();
                    Scan();
                }
                Upload();
                UpdateLights(eye);
            }
            return chunks.Count > 0;
        }

        void Watch(Entry e)
        {
            e.watch = 30;
            watched.Add(e);
        }

        void Scan()
        {
            scannedVersion = dirtyVersion;
            nextScan = ScanInterval;
            scan++;
            foreach (var r in Object.FindObjectsByType<MeshRenderer>(FindObjectsSortMode.None))
            {
                if (!byRenderer.TryGetValue(r, out var e))
                {
                    if (!r.TryGetComponent<MeshFilter>(out var filter)) continue;
                    byRenderer.Add(r, e = new Entry { renderer = r, filter = filter });
                    entries.Add(e);
                    Check(e);
                }
                e.scan = scan;
            }
            for (int i = entries.Count - 1; i >= 0; i--)
            {
                var e = entries[i];
                if (e.scan == scan) continue; // inactive objects are not found either and come back when enabled
                Release(e);
                byRenderer.Remove(e.renderer);
                watched.Remove(e);
                entries[i] = entries[^1];
                entries.RemoveAt(entries.Count - 1);
            }
            lights.Clear();
            lights.AddRange(Object.FindObjectsByType<Light>(FindObjectsSortMode.None));
        }

        // Brings one object's instance data up to date. Returns true if it moved.
        bool Check(Entry e)
        {
            var r = e.renderer;
            bool shown = r != null && e.filter != null && r.enabled && r.gameObject.activeInHierarchy && (builtLayers & (1 << r.gameObject.layer)) != 0;
            var mesh = shown ? e.filter.sharedMesh : null;
            if (mesh != e.mesh)
            {
                Release(e);
                if (mesh != null) Register(e, mesh);
            }
            if (e.mesh == null) return false;
            var matrix = r.localToWorldMatrix; // identity for statically batched renderers, whose mesh is in world space
            bool moved = matrix != e.matrix;
            if (moved)
            {
                e.matrix = matrix;
                voxelsChanged = true;
            }
            r.GetSharedMaterials(materials);
            int offset = r.isPartOfStaticBatch ? r.subMeshStartIndex : 0;
            foreach (var (slot, sub) in e.slots)
            {
                int m = Mathf.Min(sub - offset, materials.Count - 1);
                Write(slot, matrix, m >= 0 ? materials[m] : null);
            }
            return moved;
        }

        void Write(int slot, in Matrix4x4 matrix, Material m)
        {
            Color albedo = Color.gray.linear, emission = Color.black;
            float extra = 0, rough = 0.8f;
            if (m != null)
            {
                albedo = m.HasColor(BaseColorId) ? m.GetColor(BaseColorId).linear : m.HasColor(ColorId) ? m.GetColor(ColorId).linear : albedo;
                if (m.HasTexture(BaseMapId)) albedo *= TextureColor(m.GetTexture(BaseMapId));
                if (m.IsKeywordEnabled("_EMISSION") && m.HasColor(EmissionColorId))
                {
                    emission = m.GetColor(EmissionColorId); // an HDR property, so already linear
                    if (m.HasTexture(EmissionMapId)) emission *= TextureColor(m.GetTexture(EmissionMapId));
                }
                if (m.HasFloat(SmoothnessId)) rough = 1 - Mathf.Clamp01(m.GetFloat(SmoothnessId));
                extra = (m.HasFloat(MetallicId) ? Mathf.Clamp01(m.GetFloat(MetallicId)) : 0) + (m.HasFloat(CullId) && m.GetFloat(CullId) == 0 ? 2 : 0);
            }
            int o = slot * Stride;
            bool changed = false;
            Set(o, matrix.GetRow(0), ref changed);
            Set(o + 1, matrix.GetRow(1), ref changed);
            Set(o + 2, matrix.GetRow(2), ref changed);
            // Mirroring flips the winding, so the voxelizer swaps two corners back.
            Set(o + 3, new Vector4(albedo.r, albedo.g, albedo.b, (1 + rough) * (matrix.determinant < 0 ? -1 : 1)), ref changed);
            if ((data[o + 4].w >= 2) != (extra >= 2) || ((Vector3)data[o + 4] != Vector3.zero) != (emission.maxColorComponent > 0)) voxelsChanged = true;
            Set(o + 4, new Vector4(emission.r, emission.g, emission.b, extra), ref changed);
            if (changed) MarkDirty(o);
        }

        void Set(int i, Vector4 value, ref bool changed)
        {
            if (data[i].Equals(value)) return;
            data[i] = value;
            changed = true;
        }

        void MarkDirty(int from)
        {
            dirtyFrom = Mathf.Min(dirtyFrom, from);
            dirtyTo = Mathf.Max(dirtyTo, from + Stride);
        }

        void Register(Entry e, Mesh mesh)
        {
            e.mesh = mesh;
            e.matrix = Matrix4x4.zero; // counts as moved
            if (!meshes.TryGetValue(mesh, out var ranges)) meshes.Add(mesh, ranges = LoadMesh(mesh));
            // A static batch is one shared mesh; each renderer draws only its own submeshes.
            int from = 0, to = ranges.Length;
            if (e.renderer.isPartOfStaticBatch)
            {
                e.renderer.GetSharedMaterials(materials);
                from = e.renderer.subMeshStartIndex;
                to = Mathf.Min(to, from + materials.Count);
            }
            for (int sub = from; sub < to; sub++)
            {
                var range = ranges[sub];
                if (range.triangles == 0) continue;
                int slot;
                if (free.TryGetValue((mesh, sub), out var pool) && pool.Count > 0)
                {
                    slot = pool.Pop(); // same mesh and submesh, so its chunks are already in place
                    idleTriangles -= range.triangles;
                }
                else
                {
                    if (triangles + range.triangles > builtMax || data.Count / Stride >= MaxInstances)
                    {
                        if (!warned) Debug.LogWarning($"Fumen: scene exceeds Max Triangles ({builtMax}) or {MaxInstances} surfaces; the rest is skipped.");
                        warned = true;
                        continue;
                    }
                    slot = data.Count / Stride;
                    for (int i = 0; i < Stride; i++) data.Add(Vector4.zero);
                    triangles += range.triangles;
                    for (int t = 0; t < range.triangles; t += ChunkTriangles)
                        chunks.Add(new Vector4Int { x = range.first + t * 3, y = Mathf.Min(ChunkTriangles, range.triangles - t), w = slot });
                    structureChanged = true;
                }
                e.slots.Add((slot, sub));
            }
        }

        void Release(Entry e)
        {
            foreach (var (slot, sub) in e.slots)
            {
                // A zero transform collapses the triangles, which the voxelizer skips.
                for (int i = 0; i < Stride; i++) data[slot * Stride + i] = Vector4.zero;
                MarkDirty(slot * Stride);
                if (!free.TryGetValue((e.mesh, sub), out var pool)) free.Add((e.mesh, sub), pool = new Stack<int>());
                pool.Push(slot);
                idleTriangles += meshes[e.mesh][sub].triangles;
                voxelsChanged = true;
            }
            e.slots.Clear();
            e.mesh = null;
        }

        SubRange[] LoadMesh(Mesh mesh)
        {
            var ranges = new SubRange[mesh.subMeshCount];
            int baseVertex = vertices.Count;
            if (mesh.isReadable) mesh.GetVertices(meshVertices);
            else if (!ReadVerticesFromGpu(mesh, meshVertices)) return ranges;
            vertices.AddRange(meshVertices);
            int[] gpuIndices = mesh.isReadable ? null : ReadIndicesFromGpu(mesh);
            for (int sub = 0; sub < ranges.Length; sub++)
            {
                var d = mesh.GetSubMesh(sub);
                if (d.topology != MeshTopology.Triangles) continue;
                ranges[sub] = new SubRange { first = indices.Count, triangles = d.indexCount / 3 };
                if (gpuIndices == null)
                {
                    mesh.GetIndices(meshIndices, sub);
                    foreach (int i in meshIndices) indices.Add(i + baseVertex);
                }
                else
                {
                    for (int i = 0; i < d.indexCount; i++) indices.Add(gpuIndices[d.indexStart + i] + d.baseVertex + baseVertex);
                }
            }
            return ranges;
        }

        // Meshes without Read/Write only exist on the GPU. Reading them back stalls once per mesh, when it first appears.
        static bool ReadVerticesFromGpu(Mesh mesh, List<Vector3> result)
        {
            result.Clear();
            if (mesh.GetVertexAttributeFormat(VertexAttribute.Position) != VertexAttributeFormat.Float32) return false;
            int stream = mesh.GetVertexAttributeStream(VertexAttribute.Position);
            int offset = mesh.GetVertexAttributeOffset(VertexAttribute.Position) / 4;
            int stride = mesh.GetVertexBufferStride(stream) / 4;
            using var buffer = mesh.GetVertexBuffer(stream);
            var raw = new float[buffer.count * buffer.stride / 4];
            buffer.GetData(raw);
            for (int i = 0; i < mesh.vertexCount; i++)
                result.Add(new Vector3(raw[i * stride + offset], raw[i * stride + offset + 1], raw[i * stride + offset + 2]));
            return true;
        }

        static int[] ReadIndicesFromGpu(Mesh mesh)
        {
            using var buffer = mesh.GetIndexBuffer();
            var result = new int[buffer.count];
            if (mesh.indexFormat == IndexFormat.UInt32)
            {
                buffer.GetData(result);
                return result;
            }
            var small = new ushort[buffer.count];
            buffer.GetData(small);
            for (int i = 0; i < small.Length; i++) result[i] = small[i];
            return result;
        }

        void Upload()
        {
            if (structureChanged)
            {
                Vertices = Append(Vertices, vertices, uploadedVertices, 12);
                Indices = Append(Indices, indices, uploadedIndices, 4);
                Chunks = Append(Chunks, chunks, 0, 16);
                Instances = Append(Instances, data, 0, 16);
                uploadedVertices = vertices.Count;
                uploadedIndices = indices.Count;
                Version++;
            }
            else if (dirtyTo > dirtyFrom)
            {
                Instances.SetData(data, dirtyFrom, dirtyFrom, dirtyTo - dirtyFrom);
                if (voxelsChanged) Version++;
            }
            structureChanged = voxelsChanged = false;
            dirtyFrom = int.MaxValue;
            dirtyTo = 0;
        }

        // Uploads everything after `from`, growing the buffer with room to spare.
        static GraphicsBuffer Append<T>(GraphicsBuffer buffer, List<T> source, int from, int stride) where T : struct
        {
            if (source.Count == 0) return buffer;
            if (buffer == null || buffer.count < source.Count)
            {
                buffer?.Release();
                buffer = new GraphicsBuffer(GraphicsBuffer.Target.Structured, source.Count + source.Count / 2, stride);
                from = 0;
            }
            if (source.Count > from) buffer.SetData(source, from, from, source.Count - from);
            return buffer;
        }

        void UpdateLights(Vector3 eye)
        {
            near.Clear();
            Light sun = null;
            foreach (var l in lights)
            {
                if (l == null || !l.isActiveAndEnabled || l.intensity <= 0 || l.lightmapBakeType == LightmapBakeType.Baked) continue;
                if (l.type == LightType.Directional)
                {
                    if (sun == null || l == RenderSettings.sun || (sun != RenderSettings.sun && l.intensity > sun.intensity)) sun = l;
                }
                else if (l.type == LightType.Point || l.type == LightType.Spot)
                {
                    near.Add(((l.transform.position - eye).sqrMagnitude, l));
                }
            }
            SunDirection = sun != null ? -sun.transform.forward : Vector3.up;
            // Our sun is 0.53 degrees wide.
            SunDirection += new Vector4(0, 0, 0, Mathf.Tan(0.265f * Mathf.Deg2Rad));
            SunColor = sun != null ? Radiance(sun) : Vector4.zero;

            if (near.Count > MaxLights) near.Sort((a, b) => a.distance.CompareTo(b.distance));
            LightCount = Mathf.Min(near.Count, MaxLights);
            bool changed = seenSunDirection != SunDirection || seenSunColor != SunColor || seenLights != LightCount ||
                           seenProbe != RenderSettings.ambientProbe;
            for (int i = 0; i < LightCount; i++)
            {
                var l = near[i].light;
                Vector4 position = l.transform.position;
                position.w = 1 / Mathf.Max(l.range * l.range, 0.0001f);
                Vector4 color = Radiance(l);
                Vector4 spot = new Vector4(0, 0, 0, 1);
                if (l.type == LightType.Spot)
                {
                    float outer = Mathf.Cos(Mathf.Deg2Rad * l.spotAngle * 0.5f);
                    float inner = Mathf.Cos(Mathf.Deg2Rad * l.innerSpotAngle * 0.5f);
                    float scale = 1 / Mathf.Max(inner - outer, 0.001f);
                    spot = l.transform.forward;
                    spot.w = -outer * scale;
                    color.w = scale;
                }
                changed |= lightData[i * 3] != position || lightData[i * 3 + 1] != color || lightData[i * 3 + 2] != spot;
                lightData[i * 3] = position;
                lightData[i * 3 + 1] = color;
                lightData[i * 3 + 2] = spot;
            }
            if (changed) LightVersion++;
            seenSunDirection = SunDirection;
            seenSunColor = SunColor;
            seenProbe = RenderSettings.ambientProbe;
            seenLights = LightCount;
            Lights ??= new GraphicsBuffer(GraphicsBuffer.Target.Structured, lightData.Length, 16);
            Lights.SetData(lightData);
        }

        // URP Lambert: radiance = albedo * color * attenuation * N.L. w stays 0.
        static Vector4 Radiance(Light l)
        {
            Color c = l.color.linear * (l.intensity * l.bounceIntensity);
            if (l.useColorTemperature && GraphicsSettings.lightsUseColorTemperature) c *= Mathf.CorrelatedColorTemperatureToRGB(l.colorTemperature);
            return new Vector4(c.r, c.g, c.b, 0);
        }

        // Average color, linear. White until its turn comes: one texture is averaged per frame.
        Color TextureColor(Texture t)
        {
            if (t == null) return Color.white;
            if (textureColors.TryGetValue(t, out var c)) return c;
            textureColors.Add(t, Color.white);
            textureQueue.Enqueue(t);
            return Color.white;
        }

        void AverageNextTexture()
        {
            if (textureQueue.Count == 0) return;
            var t = textureQueue.Dequeue();
            if (t == null) return;
            if (pixel == null) pixel = new RenderTexture(1, 1, 0, RenderTextureFormat.ARGBHalf, RenderTextureReadWrite.Linear);
            var previous = RenderTexture.active;
            Graphics.Blit(t, pixel); // one pixel covering the whole texture samples its smallest mip
            RenderTexture.active = previous;
            AsyncGPUReadback.Request(pixel, 0, TextureFormat.RGBAFloat, request =>
            {
                if (!request.hasError) textureColors[t] = request.GetData<Color>()[0];
            });
        }

        void Clear()
        {
            entries.Clear();
            byRenderer.Clear();
            watched.Clear();
            meshes.Clear();
            free.Clear();
            vertices.Clear();
            indices.Clear();
            chunks.Clear();
            data.Clear();
            triangles = idleTriangles = uploadedVertices = uploadedIndices = 0;
            dirtyFrom = int.MaxValue;
            dirtyTo = 0;
            scannedVersion = -1;
            structureChanged = true;
            warned = false;
        }

        public void Dispose()
        {
            Clear();
            Vertices?.Release();
            Indices?.Release();
            Chunks?.Release();
            Instances?.Release();
            Lights?.Release();
            Vertices = Indices = Chunks = Instances = Lights = null;
            CoreUtils.Destroy(pixel);
            pixel = null;
        }

        static readonly int BaseColorId = Shader.PropertyToID("_BaseColor");
        static readonly int ColorId = Shader.PropertyToID("_Color");
        static readonly int BaseMapId = Shader.PropertyToID("_BaseMap");
        static readonly int EmissionColorId = Shader.PropertyToID("_EmissionColor");
        static readonly int EmissionMapId = Shader.PropertyToID("_EmissionMap");
        static readonly int MetallicId = Shader.PropertyToID("_Metallic");
        static readonly int SmoothnessId = Shader.PropertyToID("_Smoothness");
        static readonly int CullId = Shader.PropertyToID("_Cull");
    }
}
