using System.Numerics;

namespace MediaProcessing.Core.Dedup;

public static class Hamming
{
    public static int Distance(ulong a, ulong b) => BitOperations.PopCount(a ^ b);
}

/// <summary>Finds hashes within a Hamming distance without comparing against every entry.</summary>
public sealed class BkTree<T>
{
    private sealed record Node(ulong Key, List<T> Values, Dictionary<int, Node> Children);

    private Node? _root;

    public void Add(ulong key, T value)
    {
        if (_root is null)
        {
            _root = new Node(key, [value], []);
            return;
        }

        var node = _root;
        while (true)
        {
            var distance = Hamming.Distance(node.Key, key);
            if (distance == 0)
            {
                node.Values.Add(value);
                return;
            }

            if (!node.Children.TryGetValue(distance, out var child))
            {
                node.Children[distance] = new Node(key, [value], []);
                return;
            }

            node = child;
        }
    }

    public IEnumerable<T> Find(ulong key, int radius)
    {
        var pending = new Stack<Node>();
        if (_root is not null)
        {
            pending.Push(_root);
        }

        while (pending.TryPop(out var node))
        {
            var distance = Hamming.Distance(node.Key, key);
            if (distance <= radius)
            {
                foreach (var value in node.Values)
                {
                    yield return value;
                }
            }

            foreach (var (edge, child) in node.Children)
            {
                if (edge >= distance - radius && edge <= distance + radius)
                {
                    pending.Push(child);
                }
            }
        }
    }
}
