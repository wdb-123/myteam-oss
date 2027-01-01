// Build-time only. Keep the slot numbers and crop rectangles in sync with iPhone PhonePortrait.
import java.awt.Graphics2D;
import java.awt.RenderingHints;
import java.awt.image.BufferedImage;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.file.Path;
import java.util.Base64;
import javax.imageio.ImageIO;

class Portraits {
    private static void emit(BufferedImage image) throws IOException {
        int size = 96;
        double scale = (double) size / Math.max(image.getWidth(), image.getHeight());
        int w = (int) Math.round(image.getWidth() * scale);
        int h = (int) Math.round(image.getHeight() * scale);
        BufferedImage icon = new BufferedImage(size, size, BufferedImage.TYPE_INT_ARGB);
        Graphics2D g = icon.createGraphics();
        g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BICUBIC);
        g.drawImage(image, (size - w) / 2, (size - h) / 2, w, h, null);
        g.dispose();
        ByteArrayOutputStream buffer = new ByteArrayOutputStream();
        ImageIO.write(icon, "png", buffer);
        System.out.println("'data:image/png;base64," + Base64.getEncoder().encodeToString(buffer.toByteArray()) + "',");
    }

    public static void main(String[] args) throws IOException {
        Path resources = Path.of(args[0]);
        BufferedImage sheet = ImageIO.read(resources.resolve("role-art.png").toFile());
        System.out.println("const teamPortraits = [");
        for (int x : new int[]{21, 1191})
            for (int y : new int[]{73, 226, 374, 521, 665, 808})
                emit(sheet.getSubimage(x, y, 106, 106));
        for (String name : new String[]{"gengar","chikorita","pikachu","charizard","blastoise","psyduck","meowth"})
            emit(ImageIO.read(resources.resolve(name + ".png").toFile()));
        System.out.println("];");
    }
}
