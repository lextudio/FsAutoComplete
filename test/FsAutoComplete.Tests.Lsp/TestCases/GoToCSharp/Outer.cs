namespace GoToCSharp
{
    public class Outer
    {
        public int Take(Nested nested) { return nested.Value; }

        public class Nested
        {
            public int Value;
        }
    }
}
