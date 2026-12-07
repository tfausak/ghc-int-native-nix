-- Exercises the bignum backend and reports which backend it is.
-- Expected output is in Bignum.stdout.
import GHC.Num.Backend (backendName)

main :: IO ()
main = do
  putStrLn backendName
  print (product [1 .. 50 :: Integer])
  print (2 ^ (200 :: Int) :: Integer)
  let (q, r) = (2 ^ (521 :: Int) - 1) `divMod` (10 ^ (50 :: Int)) :: (Integer, Integer)
  print q
  print r
  print (gcd (2 ^ (300 :: Int) - 1) (3 ^ (200 :: Int) - 1) :: Integer)
  print (negate (7 ^ (90 :: Int)) `div` 13 :: Integer)
