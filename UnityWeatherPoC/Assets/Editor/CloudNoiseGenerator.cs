using UnityEditor;
using UnityEngine;

namespace ExtremeWeather.UnityPoC
{
    internal static class CloudNoiseGenerator
    {
        private const int GeneratorVersion = 2;

        public static Texture3D GenerateOrLoad(string assetPath, int size)
        {
            string expectedName = $"ExtremeWeather Cloud Noise v{GeneratorVersion}";
            Texture3D existing = AssetDatabase.LoadAssetAtPath<Texture3D>(assetPath);
            if (existing != null
                && existing.width == size
                && existing.height == size
                && existing.depth == size
                && existing.name == expectedName)
            {
                return existing;
            }

            if (existing != null)
            {
                AssetDatabase.DeleteAsset(assetPath);
            }

            Texture3D texture = new Texture3D(size, size, size, TextureFormat.RGBA32, true)
            {
                name = expectedName,
                filterMode = FilterMode.Trilinear,
                wrapMode = TextureWrapMode.Repeat,
                anisoLevel = 0
            };

            Color32[] voxels = new Color32[size * size * size];
            int index = 0;
            for (int z = 0; z < size; z++)
            {
                for (int y = 0; y < size; y++)
                {
                    for (int x = 0; x < size; x++)
                    {
                        Vector3 uvw = new Vector3(x, y, z) / size;
                        float baseFbm = PeriodicFbm(uvw, 3, 17);
                        Vector3 broadCoordinates = PeriodicWarp(
                            uvw,
                            0.052f,
                            new Vector3(0.13f, 0.41f, 0.67f));
                        Vector3 fineCoordinates = PeriodicWarp(
                            uvw,
                            0.027f,
                            new Vector3(0.71f, 0.23f, 0.47f));
                        float broadCells = PeriodicWorleyBillow(broadCoordinates, 5, 71);
                        float fineCells = PeriodicWorleyBillow(fineCoordinates, 13, 131);
                        float detailFbm = PeriodicFbm(
                            OffsetAndWrap(fineCoordinates, new Vector3(0.37f, 0.19f, 0.61f)),
                            9,
                            211);

                        voxels[index++] = new Color32(
                            ToByte(baseFbm),
                            ToByte(broadCells),
                            ToByte(fineCells),
                            ToByte(detailFbm));
                    }
                }
            }

            texture.SetPixels32(voxels);
            texture.Apply(true, false);
            AssetDatabase.CreateAsset(texture, assetPath);
            AssetDatabase.SaveAssets();
            Debug.Log($"Generated {size}^3 periodic cloud-noise texture at {assetPath}");
            return texture;
        }

        private static float PeriodicFbm(Vector3 uvw, int basePeriod, int seed)
        {
            float first = PeriodicValueNoise(uvw, basePeriod, seed);
            float second = PeriodicValueNoise(uvw, basePeriod * 2, seed + 23);
            float third = PeriodicValueNoise(uvw, basePeriod * 4, seed + 47);
            return Mathf.Clamp01(first * 0.57f + second * 0.29f + third * 0.14f);
        }

        private static float PeriodicValueNoise(Vector3 uvw, int period, int seed)
        {
            Vector3 position = uvw * period;
            int x0 = Mathf.FloorToInt(position.x);
            int y0 = Mathf.FloorToInt(position.y);
            int z0 = Mathf.FloorToInt(position.z);
            float tx = Smooth(position.x - x0);
            float ty = Smooth(position.y - y0);
            float tz = Smooth(position.z - z0);

            float n000 = Lattice(x0, y0, z0, period, seed);
            float n100 = Lattice(x0 + 1, y0, z0, period, seed);
            float n010 = Lattice(x0, y0 + 1, z0, period, seed);
            float n110 = Lattice(x0 + 1, y0 + 1, z0, period, seed);
            float n001 = Lattice(x0, y0, z0 + 1, period, seed);
            float n101 = Lattice(x0 + 1, y0, z0 + 1, period, seed);
            float n011 = Lattice(x0, y0 + 1, z0 + 1, period, seed);
            float n111 = Lattice(x0 + 1, y0 + 1, z0 + 1, period, seed);

            float x00 = Mathf.Lerp(n000, n100, tx);
            float x10 = Mathf.Lerp(n010, n110, tx);
            float x01 = Mathf.Lerp(n001, n101, tx);
            float x11 = Mathf.Lerp(n011, n111, tx);
            return Mathf.Lerp(Mathf.Lerp(x00, x10, ty), Mathf.Lerp(x01, x11, ty), tz);
        }

        private static float PeriodicWorleyBillow(Vector3 uvw, int cells, int seed)
        {
            Vector3 position = uvw * cells;
            int baseX = Mathf.FloorToInt(position.x);
            int baseY = Mathf.FloorToInt(position.y);
            int baseZ = Mathf.FloorToInt(position.z);
            float nearestSquared = float.MaxValue;

            for (int z = -1; z <= 1; z++)
            {
                for (int y = -1; y <= 1; y++)
                {
                    for (int x = -1; x <= 1; x++)
                    {
                        int cellX = baseX + x;
                        int cellY = baseY + y;
                        int cellZ = baseZ + z;
                        int wrappedX = PositiveModulo(cellX, cells);
                        int wrappedY = PositiveModulo(cellY, cells);
                        int wrappedZ = PositiveModulo(cellZ, cells);
                        Vector3 feature = new Vector3(
                            cellX + Hash01(wrappedX, wrappedY, wrappedZ, seed),
                            cellY + Hash01(wrappedX, wrappedY, wrappedZ, seed + 1),
                            cellZ + Hash01(wrappedX, wrappedY, wrappedZ, seed + 2));
                        nearestSquared = Mathf.Min(nearestSquared, (feature - position).sqrMagnitude);
                    }
                }
            }

            float normalizedDistance = Mathf.Clamp01(Mathf.Sqrt(nearestSquared) * 0.94f);
            return Mathf.Pow(1f - normalizedDistance, 0.72f);
        }

        private static float Lattice(int x, int y, int z, int period, int seed)
        {
            return Hash01(
                PositiveModulo(x, period),
                PositiveModulo(y, period),
                PositiveModulo(z, period),
                seed);
        }

        private static float Hash01(int x, int y, int z, int seed)
        {
            unchecked
            {
                uint hash = (uint)x * 0x8DA6B343u;
                hash ^= (uint)y * 0xD8163841u;
                hash ^= (uint)z * 0xCB1AB31Fu;
                hash ^= (uint)seed * 0x165667B1u;
                hash ^= hash >> 16;
                hash *= 0x7FEB352Du;
                hash ^= hash >> 15;
                hash *= 0x846CA68Bu;
                hash ^= hash >> 16;
                return (hash & 0x00FFFFFFu) / 16777215f;
            }
        }

        private static Vector3 OffsetAndWrap(Vector3 value, Vector3 offset)
        {
            Vector3 shifted = value + offset;
            return new Vector3(
                shifted.x - Mathf.Floor(shifted.x),
                shifted.y - Mathf.Floor(shifted.y),
                shifted.z - Mathf.Floor(shifted.z));
        }

        private static Vector3 PeriodicWarp(Vector3 uvw, float strength, Vector3 phase)
        {
            const float Tau = Mathf.PI * 2f;
            Vector3 displacement = new Vector3(
                Mathf.Sin(Tau * (uvw.y + uvw.z + phase.x)),
                Mathf.Sin(Tau * (uvw.z + uvw.x + phase.y)),
                Mathf.Sin(Tau * (uvw.x + uvw.y + phase.z)));
            return OffsetAndWrap(uvw, displacement * strength);
        }

        private static int PositiveModulo(int value, int modulus)
        {
            int result = value % modulus;
            return result < 0 ? result + modulus : result;
        }

        private static float Smooth(float value)
        {
            return value * value * (3f - 2f * value);
        }

        private static byte ToByte(float value)
        {
            return (byte)Mathf.RoundToInt(Mathf.Clamp01(value) * 255f);
        }
    }
}
